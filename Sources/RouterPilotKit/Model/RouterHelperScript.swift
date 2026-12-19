import CryptoKit
import Foundation

/// Shell helper that lives at /etc/vpnsplit/pilot.sh on the router. On connect,
/// the app checks `/etc/vpnsplit/pilot.sh` (executable bit, `.ver` file, and
/// content MD5 digest) and uploads it atomically only when missing, stale, or
/// damaged. BusyBox ash only: no bashisms.
enum RouterHelperScript {
    static let path = "/etc/vpnsplit/pilot.sh"

    /// Fingerprint of `text` (FNV-1a). Cached answers from another helper
    /// version are thrown away.
    static let version: String = {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return String(h, radix: 16)
    }()

    /// Lowercase hex MD5 digest of `text` for verifying `/etc/vpnsplit/pilot.sh`
    /// contents against OpenWrt BusyBox `md5sum`.
    static let md5: String = {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }()

    static let text = #"""
#!/bin/sh
# RouterPilot helper. Installed by the Mac app on connect.
CMD=$1
[ -n "$CMD" ] && shift

# Command journal in /tmp (gone after a reboot): who called which command.
# The app sets PILOT_CLIENT=ios|mac; cron and the rollback timer call
# themselves cron|router. Stdin is never written down, and for commands
# that carry secrets or key files not even the arguments are.
CMDLOG=/tmp/pilot-cmdlog
# Skip the journal for read-only polls; keep mutations (set-*, ctl-set, mode, …).
if [ -n "$CMD" ] && [ "$CMD" != cmdlog ]; then
	case "$CMD" in
		status|health|probe|devices|domains|leases|dns|stats|wifi-air|device-info|clients-json|client-rates|client-usage|ctl-list|settings|caps|usage|journal|adblock|diag|safe-status|wifi-scan|keys|iface-list|iface-live|iface-create-options|zone-lines|name-lines|pkg-status|xray-check|xray-ua-get)
			: ;;
		iface-state)
			if [ $# -gt 0 ]; then
				LOGARGS=$(echo "$*" | tr -d '|\r\n' | cut -c1-200)
				echo "$(date '+%Y-%m-%dT%H:%M:%S%z') | client=${PILOT_CLIENT:-unknown} | ip=${SSH_CLIENT%% *} | cmd=$CMD | args=$LOGARGS" >> $CMDLOG 2>/dev/null
			fi
			;;
		*)
			case "$CMD" in
				apply-key|delete-key|detach-key|iface-up|iface-down|iface-delete|iface-set|restart-vpn|set-mode|xray-apply|xray-setup|xray-stop)
					rm -f /tmp/pilot-tuns.cache 2>/dev/null
					;;
			esac
			case "$CMD" in
				set-password|apply-key|export-key|delete-key|detach-key|set-wifi|iface-set|xray-hwid|xray-ua-set|xray-fetch|xray-apply|xray-setup|xray-stop) LOGARGS="(hidden)" ;;
				*) LOGARGS=$(echo "$*" | tr -d '|\r\n' | cut -c1-200) ;;
			esac
			echo "$(date '+%Y-%m-%dT%H:%M:%S%z') | client=${PILOT_CLIENT:-unknown} | ip=${SSH_CLIENT%% *} | cmd=$CMD | args=$LOGARGS" >> $CMDLOG 2>/dev/null
			# Ring buffer: past ~1200 lines keep the newest 800.
			if [ "$(wc -l < $CMDLOG 2>/dev/null)" -gt 1200 ] 2>/dev/null; then
				tail -n 800 $CMDLOG > $CMDLOG.$$ 2>/dev/null && mv $CMDLOG.$$ $CMDLOG
			fi
			;;
	esac
fi

SECRETS=/etc/vpnsplit/secrets
BLOCK_NFT=/etc/nftables.d/35-pilot-block.nft
BLOCK_LIST=/etc/vpnsplit/blocked-ips
BLOCK_MACS=/etc/vpnsplit/blocked-macs
FULL_NFT=/etc/nftables.d/36-pilot-fullvpn.nft
NAMES=/etc/vpnsplit/device-names
# Persistent Apple product ids reported by the app on connect (iPhone/iPad
# never put their model into mDNS). mac<TAB>model, e.g. iPhone17,3.
SELF_MODELS=/etc/vpnsplit/device-models
MDNS_CACHE=/tmp/pilot-mdns
DEVINFO=/tmp/pilot-devinfo
DHCP_VC=/tmp/pilot-dhcp-vendor
VC_HOOK=/etc/hotplug.d/dhcp/40-pilot-vendor
CTL_RULES=/etc/vpnsplit/device-rules
CTL_NFT=/usr/share/nftables.d/ruleset-post/37-pilot-ctl.nft
CTL_STATE=/tmp/pilot-ctl
CTL_ZONES=/etc/vpnsplit/timezones
CRON=/etc/crontabs/root
SAFE_DIR=/tmp/pilot-safe
DNS_CONF=/etc/vpnsplit/dns.conf
DNS_MODE_FILE=/tmp/vpnsplit.dns-mode
PROBE_FILE=/tmp/pilot-probe
# One small file for every interface. A rewrite replaces a single port's row.
IFACE_FILE=/tmp/pilot-ifaces
MIGRATED_FILE=/tmp/pilot-migrated-from
PROBE_LOCK="${PROBE_FILE}.lock"
PREFIX_LOCK=/tmp/pilot-prefix.lock
PROBE_MAX_AGE=120
PROBE_MAX_TARGETS=4
HANDSHAKE_MAX_AGE=180

# Cheap fingerprint of everything `caps` depends on: firmware build, kernel,
# installed packages, and the radios' band / country / on-off state (a radio
# that is off lists no channels).
caps_key() {
	{
		cat /etc/openwrt_version 2>/dev/null
		uname -r
		ls -l --full-time /lib/apk/db/installed /usr/lib/opkg/status 2>/dev/null
		uci -q show wireless | grep -E '^wireless\.radio[0-9]+\.(band|country|disabled)='
	} | md5sum | cut -c1-12
}

valid_mac() {
	echo "$1" | grep -qE '^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$'
}

# AP netdev for radio N. Prefer the live phy from iwinfo; fall back to phyN-ap0.
wifi_ap_iface() {
	_wai_r=$1
	_wai_p=$(iwinfo nl80211 phyname radio$_wai_r 2>/dev/null)
	if [ -n "$_wai_p" ] && { [ -d "/sys/class/net/${_wai_p}-ap0" ] || [ -e "/sys/class/net/${_wai_p}-ap0" ]; }; then
		echo "${_wai_p}-ap0"
		return
	fi
	echo "phy${_wai_r}-ap0"
}

wifi_flag_or() {
	_wfo=$(uci -q get "$1")
	if [ -z "$_wfo" ]; then echo "$2"; else echo "$_wfo"; fi
}

# Live radio readings. Empty values stay empty so the app can show unknown.
wifi_live_status() {
	_wls_r=$1
	_wls_if=$(wifi_ap_iface "$_wls_r")
	_wls_info=$(iwinfo "$_wls_if" info 2>/dev/null)
	_wls_tx=$(printf '%s\n' "$_wls_info" | awk '/Tx-Power:/ { for (i=1;i<=NF;i++) if ($i ~ /dBm/) { v=$(i-1); gsub(/[^0-9.-]/, "", v); print v; exit } }')
	_wls_freq=$(printf '%s\n' "$_wls_info" | awk '/Channel:/ {
		for (i=1;i<=NF;i++) if ($i ~ /GHz/) {
			v=$i; gsub(/[^0-9.]/, "", v)
			if (v+0>0) { printf "%d", v*1000; exit }
		}
	}')
	_wls_noise=$(printf '%s\n' "$_wls_info" | awk '/Noise:/ { for (i=1;i<=NF;i++) if ($i=="Noise:") { v=$(i+1); gsub(/[^0-9.-]/, "", v); print v; exit } }')
	_wls_mode=$(printf '%s\n' "$_wls_info" | awk '
		BEGIN { m="" }
		/HW Mode/ {
			line=tolower($0)
			if (line ~ /be/) m="BE"
			else if (line ~ /ax/) m="AX"
			else if (line ~ /ac/) m="AC"
			else if (line ~ /802.11n/ || line ~ /\/n/) m="N"
			else if (line ~ /802.11g/) m="G"
			else if (line ~ /802.11a/) m="A"
		}
		END { print m }
	')
	if [ -z "$_wls_tx" ]; then
		_wls_tx=$(iwinfo "$_wls_if" txpower 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/) { print $i; exit } }')
	fi
	if [ -z "$_wls_freq" ] || [ -z "$_wls_noise" ]; then
		_wls_iw=$(iw dev "$_wls_if" info 2>/dev/null)
		[ -z "$_wls_freq" ] && _wls_freq=$(printf '%s\n' "$_wls_iw" | awk '/channel/ { for (i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/ && $(i+1)=="MHz") { print $i; exit } }')
	fi
	if [ -z "$_wls_noise" ]; then
		_wls_noise=$(iw dev "$_wls_if" survey dump 2>/dev/null | awk '/in use/ { u=1 } u && /noise:/ { print $2; exit }')
	fi
	echo "wifi${_wls_r}_live_txpower=${_wls_tx}"
	echo "wifi${_wls_r}_live_mode=${_wls_mode}"
	echo "wifi${_wls_r}_live_freq=${_wls_freq}"
	echo "wifi${_wls_r}_live_noise=${_wls_noise}"
}

wifi_width_ok() {
	_wwo_ch=$1
	_wwo_ht=$2
	_wwo_band=$3
	[ -z "$_wwo_ht" ] && return 0
	[ -z "$_wwo_ch" ] || [ "$_wwo_ch" = auto ] && return 0
	_wwo_w=$(printf '%s' "$_wwo_ht" | sed 's/^[A-Z]*//')
	case "$_wwo_w" in ""|*[!0-9]*) return 0 ;; esac
	if [ "$_wwo_band" = 2g ]; then
		[ "$_wwo_w" -le 40 ] || return 1
		return 0
	fi
	# 6 GHz widths are independent of the 5 GHz 160 MHz channel blocks.
	if [ "$_wwo_band" = 6g ]; then
		[ "$_wwo_w" -le 320 ] || return 1
		return 0
	fi
	if [ "$_wwo_w" -ge 160 ]; then
		case "$_wwo_ch" in
			36|40|44|48|52|56|60|64|100|104|108|112|116|120|124|128) return 0 ;;
			*) return 1 ;;
		esac
	fi
	if [ "$_wwo_w" -ge 80 ]; then
		case "$_wwo_ch" in
			165) return 1 ;;
		esac
	fi
	return 0
}

valid_ipv6() {
	case "$1" in
		""|*[!0-9a-fA-F:]*) return 1 ;;
		*:::*) return 1 ;;
		*::*::*) return 1 ;;
		*:*) ;;
		*) return 1 ;;
	esac
	echo "$1" | grep -qiE '^([0-9a-f]{1,4}:){7}[0-9a-f]{1,4}$|^(([0-9a-f]{1,4}:){0,6}[0-9a-f]{1,4})?::(([0-9a-f]{1,4}:){0,6}[0-9a-f]{1,4})?$'
}

# VPN and diag interface names. Anything else is not interpolated.
# A leading dash is an ifup/ifdown flag (`-a` would touch every interface).
valid_ifname() {
	case "$1" in
		""|-*|*[!A-Za-z0-9_.-]*) return 1 ;;
	esac
	[ "${#1}" -le 15 ]
}

skip_bad_ifname() {
	logger -t vpnsplit "skip invalid vpn name: $1" >/dev/null 2>&1 || true
}

# Prefix-list file name. Any name, not a fixed zone file.
prefix_name_ok() {
	case "$1" in
		""|-*|*[!A-Za-z0-9_.-]*) return 1 ;;
		user-direct-ips|user-vpn-ips|builtin-direct-ips) return 1 ;;
	esac
	[ "${#1}" -le 64 ]
}

# One IPv4 address or IPv4/CIDR. Prints nothing. Returns 0 when the line is a prefix.
prefix_line_ok() {
	awk -v s="$1" 'BEGIN {
		if (s ~ /^([0-9]{1,3}\.){3}[0-9]{1,3}(\/([0-9]|[12][0-9]|3[0-2]))?$/) {
			n = split(s, a, "/")
			m = split(a[1], o, ".")
			if (m != 4) exit 1
			for (i = 1; i <= 4; i++) if (o[i] == "" || o[i] + 0 > 255) exit 1
			if (n == 2 && (a[2] == "" || a[2] + 0 > 32)) exit 1
			exit 0
		}
		exit 1
	}'
}

# count|first for a prefix file. Fails when any non-comment line is not a prefix.
prefix_file_info() {
	awk '
		/^[[:space:]]*$/ || /^#/ { next }
		{
			line = $0
			sub(/\r$/, "", line)
			if (line ~ /^([0-9]{1,3}\.){3}[0-9]{1,3}(\/([0-9]|[12][0-9]|3[0-2]))?$/) {
				split(line, a, "/")
				m = split(a[1], o, ".")
				badline = 0
				if (m != 4) badline = 1
				for (i = 1; i <= 4; i++) if (o[i] == "" || o[i] + 0 > 255) badline = 1
				if (badline) bad = 1
				else {
					n++
					if (first == "") first = line
				}
			} else bad = 1
		}
		END {
			if (bad || n + 0 == 0) exit 1
			print n "|" first
		}
	' "$1"
}

# Stable nft set name for a prefix file. Independent of the file name text.
prefix_set_name() {
	awk -v s="$1" 'BEGIN {
		h = 2166136261
		for (i = 1; i <= length(s); i++) {
			c = substr(s, i, 1)
			h = (h * 16777619 + index("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_.-", c)) % 4294967296
			if (h < 0) h = -h
		}
		printf "pf_%08x\n", h
	}'
}

# Sets used as `ip daddr @name` in the firewall table, one per line.
prefix_mark_sets() {
	nft list table inet fw4 2>/dev/null | sed -n 's/.*ip daddr @\([A-Za-z_][A-Za-z0-9_]*\).*/\1/p' | awk 'NF && !seen[$0]++'
}

# 0 when the sample prefix is an element of the set.
prefix_set_has() {
	_set=$1
	_sample=$2
	case "$_set" in
		""|-*|*[!A-Za-z0-9_]*) return 1 ;;
	esac
	prefix_line_ok "$_sample" || return 1
	nft get element inet fw4 "$_set" "{ $_sample }" >/dev/null 2>&1
}

# direct when a rule for this set marks 0x200 (nft may print 0x00000200).
# No mark on the rule keeps the file on the direct list.
prefix_set_target() {
	_set=$1
	_hit=$(nft list table inet fw4 2>/dev/null | grep -F "daddr @${_set}" | awk '
		function hexval(s,    i, c, n, d) {
			if (substr(s, 1, 2) == "0x" || substr(s, 1, 2) == "0X") s = substr(s, 3)
			n = 0
			for (i = 1; i <= length(s); i++) {
				c = tolower(substr(s, i, 1))
				d = index("0123456789abcdef", c)
				if (d == 0) return -1
				n = n * 16 + (d - 1)
			}
			return n
		}
		{
			for (i = 1; i <= NF; i++) {
				token = ""
				if ($i == "mark" && $(i + 1) == "set" && $(i + 2) ~ /^0[xX][0-9a-fA-F]+$/) token = $(i + 2)
				else if ($i == "mark" && $(i + 1) ~ /^0[xX][0-9a-fA-F]+$/) token = $(i + 1)
				if (token != "") {
					if (hexval(token) == 512) direct = 1
					else other = 1
				}
			}
		}
		END {
			if (direct) print "direct"
			else if (other) print "vpn"
			else print "direct"
		}
	')
	case "$_hit" in
		vpn) printf '%s\n' vpn ;;
		*) printf '%s\n' direct ;;
	esac
}

prefix_drop_set_rules() {
	_set=$1
	nft -a list table inet fw4 2>/dev/null | awk -v set="@${_set}" '
		/^[[:space:]]*chain / {
			chain = $2
			sub(/\{$/, "", chain)
		}
		{
			has_set = 0
			h = ""
			for (i = 1; i <= NF; i++) {
				if ($i == "daddr" && $(i + 1) == set) has_set = 1
				if ($i == "handle" && $(i + 1) ~ /^[0-9]+$/) h = $(i + 1)
			}
			if (has_set && h != "") print chain " " h
		}
	' | while read -r _chain _handle; do
		case "$_chain" in
			""|-*|*[!A-Za-z0-9_]*) continue ;;
		esac
		case "$_handle" in
			""|*[!0-9]*) continue ;;
		esac
		nft delete rule inet fw4 "$_chain" handle "$_handle" >/dev/null 2>&1 || true
	done
}

# Serialize pilot_prefix mutations and periodic restoration across probe, ctl-tick,
# zone-put, zone-del, and safe-rollback using a BusyBox-compatible mkdir lock.
acquire_prefix_lock() {
	_pl_max=${1:-10}
	_pl_i=0
	while ! mkdir "$PREFIX_LOCK" 2>/dev/null; do
		_pl_now=$(date +%s)
		_pl_then=$(cat "$PREFIX_LOCK/ts" 2>/dev/null || true)
		case "$_pl_then" in
			""|*[!0-9]*) _pl_then=$(date -r "$PREFIX_LOCK" +%s 2>/dev/null || echo "$_pl_now") ;;
		esac
		if [ $((_pl_now - _pl_then)) -gt 30 ]; then
			rm -rf "$PREFIX_LOCK" 2>/dev/null || true
			if mkdir "$PREFIX_LOCK" 2>/dev/null; then
				break
			fi
		fi
		_pl_i=$((_pl_i + 1))
		[ "$_pl_i" -ge "$_pl_max" ] && return 1
		sleep 1
	done
	printf '%s\n' "$$" > "$PREFIX_LOCK/pid" 2>/dev/null || true
	date +%s > "$PREFIX_LOCK/ts" 2>/dev/null || true
	return 0
}

release_prefix_lock() {
	_pl_owner=$(cat "$PREFIX_LOCK/pid" 2>/dev/null || true)
	if [ -z "$_pl_owner" ] || [ "$_pl_owner" = "$$" ]; then
		rm -rf "$PREFIX_LOCK" 2>/dev/null || true
	fi
}

# Load a prefix file into its own interval set and one mark rule.
prefix_apply_nft() {
	_file=$1
	_target=$2
	_set=$3
	_mark=0x200
	[ "$_target" = vpn ] && _mark=0x100
	nft list table inet fw4 >/dev/null 2>&1 || nft add table inet fw4 >/dev/null 2>&1 || return 1
	if ! nft list set inet fw4 "$_set" >/dev/null 2>&1; then
		nft add set inet fw4 "$_set" '{ type ipv4_addr; flags interval; }' >/dev/null 2>&1 || return 1
	fi
	nft flush set inet fw4 "$_set" >/dev/null 2>&1 || return 1
	_batch=$(mktemp /tmp/pilot-pf.XXXXXX) || return 1
	awk -v set="$_set" '
		BEGIN { n = 0; buf = "" }
		/^[[:space:]]*$/ || /^#/ { next }
		{
			line = $0
			sub(/\r$/, "", line)
			if (buf != "") buf = buf ", "
			buf = buf line
			n++
			if (n == 200) {
				print "add element inet fw4 " set " { " buf " }"
				buf = ""
				n = 0
			}
		}
		END {
			if (n > 0) print "add element inet fw4 " set " { " buf " }"
		}
	' "$_file" > "$_batch" || { rm -f "$_batch"; return 1; }
	if ! nft -f "$_batch" >/dev/null 2>&1; then
		rm -f "$_batch"
		return 1
	fi
	rm -f "$_batch"
	if ! nft list chain inet fw4 pilot_prefix >/dev/null 2>&1; then
		nft add chain inet fw4 pilot_prefix '{ type filter hook prerouting priority -155; policy accept; }' >/dev/null 2>&1 || return 1
	fi
	prefix_drop_set_rules "$_set"
	nft add rule inet fw4 pilot_prefix iifname "br-lan" ip daddr @"$_set" meta mark set "$_mark" >/dev/null 2>&1 || return 1
}

# Report every prefix file. Subnet lines are not printed.
report_prefix_files() {
	_pf_noglob=0
	case "$-" in *f*) _pf_noglob=1 ;; esac
	set +f
	_mark_sets=$(prefix_mark_sets 2>/dev/null)
	_seen=" "
	for _dir in /etc/vpnsplit/prefix-files /etc/vpnsplit; do
		[ -d "$_dir" ] || continue
		for _pf in "$_dir"/*; do
			[ -f "$_pf" ] || continue
			_bn=${_pf##*/}
			case "$_bn" in *.meta) continue ;; esac
			prefix_name_ok "$_bn" || continue
			case " $_seen " in *" $_bn "*) continue ;; esac
			_info=$(prefix_file_info "$_pf") || continue
			_seen="$_seen$_bn "
			_cnt=${_info%%|*}
			_sample=${_info#*|}
			_target=direct
			_meta="/etc/vpnsplit/prefix-files/${_bn}.meta"
			if [ -f "$_meta" ]; then
				_mt=$(sed -n 's/^target=//p' "$_meta" | head -n 1)
				case "$_mt" in direct|vpn) _target=$_mt ;; esac
			fi
			_active=0
			for _set in $_mark_sets; do
				case "$_set" in direct4|vpn4) continue ;; esac
				if prefix_set_has "$_set" "$_sample"; then
					_active=1
					if [ ! -f "$_meta" ]; then
						_target=$(prefix_set_target "$_set")
					fi
					break
				fi
			done
			printf 'zone_file:%s|%s|%s|%s\n' "$_bn" "$_target" "$_cnt" "$_active"
		done
	done
	[ "$_pf_noglob" = 1 ] && set -f || set +f
}

# Move every app-managed direct prefix rule to the end of pilot_prefix.
# A mark rule does not stop the packet, so the last matching mark wins.
# Direct stays ahead of a vpn prefix for the same address.
prefix_direct_rules_last() {
	_dr_noglob=0
	case "$-" in *f*) _dr_noglob=1 ;; esac
	set +f
	_dr_err=0
	for _dr_meta in /etc/vpnsplit/prefix-files/*.meta; do
		[ -f "$_dr_meta" ] || continue
		_dr_target=$(sed -n 's/^target=//p' "$_dr_meta" | head -n 1)
		[ "$_dr_target" = direct ] || continue
		_dr_set=$(sed -n 's/^set=//p' "$_dr_meta" | head -n 1)
		case "$_dr_set" in
			pf_[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
			*) continue ;;
		esac
		nft list set inet fw4 "$_dr_set" >/dev/null 2>&1 || continue
		prefix_drop_set_rules "$_dr_set"
		if ! nft add rule inet fw4 pilot_prefix iifname "br-lan" ip daddr @"$_dr_set" meta mark set 0x200 >/dev/null 2>&1; then
			_dr_err=1
		fi
	done
	[ "$_dr_noglob" = 1 ] && set -f || set +f
	return "$_dr_err"
}

# 0 when pilot_prefix already marks this set with the expected mark.
# Optional 3rd arg: pre-fetched output of `nft list chain inet fw4 pilot_prefix`.
# nft may print 0x200 or 0x00000200. A missing chain is not present.
prefix_rule_present() {
	_rp_set=$1
	_rp_mark=$2
	_rp_have_chain=0
	if [ "$#" -ge 3 ]; then
		_rp_have_chain=1
		_rp_chain=$3
	fi
	case "$_rp_set" in
		""|-*|*[!A-Za-z0-9_]*) return 1 ;;
	esac
	case "$_rp_mark" in
		0x100|0x200) ;;
		*) return 1 ;;
	esac
	if [ "$_rp_have_chain" = 1 ]; then
		printf '%s\n' "$_rp_chain"
	else
		nft list chain inet fw4 pilot_prefix 2>/dev/null
	fi | awk -v set="@${_rp_set}" -v want="$_rp_mark" '
		function hexval(s,    i, c, n, d) {
			if (substr(s, 1, 2) == "0x" || substr(s, 1, 2) == "0X") s = substr(s, 3)
			n = 0
			for (i = 1; i <= length(s); i++) {
				c = tolower(substr(s, i, 1))
				d = index("0123456789abcdef", c)
				if (d == 0) return -1
				n = n * 16 + (d - 1)
			}
			return n
		}
		BEGIN { w = hexval(want); found = 0 }
		{
			has_set = 0
			has_mark = 0
			for (i = 1; i <= NF; i++) {
				if ($i == "daddr" && $(i + 1) == set) has_set = 1
				token = ""
				if ($i == "mark" && $(i + 1) == "set" && $(i + 2) ~ /^0[xX][0-9a-fA-F]+$/) token = $(i + 2)
				else if ($i == "mark" && $(i + 1) ~ /^0[xX][0-9a-fA-F]+$/) token = $(i + 1)
				if (token != "" && hexval(token) == w) has_mark = 1
			}
			if (has_set && has_mark) found = 1
		}
		END { exit found ? 0 : 1 }
	'
}

# Put back pilot_prefix mark rules removed by a firewall reload.
# The set file and .meta stay on disk. A set that already has its mark rule is left alone,
# so a repeated probe does not add a second rule.
prefix_restore_rules() {
	_pr_wait=1
	[ "$1" = wait ] && _pr_wait=10
	_pr_noglob=0
	case "$-" in *f*) _pr_noglob=1 ;; esac
	set +f
	_pr_has_meta=0
	for _pr_meta in /etc/vpnsplit/prefix-files/*.meta; do
		if [ -f "$_pr_meta" ]; then
			_pr_has_meta=1
			break
		fi
	done
	if [ "$_pr_has_meta" = 0 ]; then
		[ "$_pr_noglob" = 1 ] && set -f || set +f
		return 0
	fi
	if ! acquire_prefix_lock "$_pr_wait"; then
		[ "$_pr_noglob" = 1 ] && set -f || set +f
		return 0
	fi
	_pr_chain=$(nft list chain inet fw4 pilot_prefix 2>/dev/null || true)
	_pr_changed=0
	_pr_rc=0
	for _pr_meta in /etc/vpnsplit/prefix-files/*.meta; do
		[ -f "$_pr_meta" ] || continue
		_pr_base=${_pr_meta##*/}
		_pr_name=${_pr_base%.meta}
		prefix_name_ok "$_pr_name" || continue
		_pr_file="/etc/vpnsplit/prefix-files/${_pr_name}"
		[ -f "$_pr_file" ] || continue
		_pr_target=$(sed -n 's/^target=//p' "$_pr_meta" | head -n 1)
		_pr_set=$(sed -n 's/^set=//p' "$_pr_meta" | head -n 1)
		case "$_pr_target" in
			direct|vpn) ;;
			*) continue ;;
		esac
		case "$_pr_set" in
			pf_[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
			*) continue ;;
		esac
		_pr_mark=0x200
		[ "$_pr_target" = vpn ] && _pr_mark=0x100
		if prefix_rule_present "$_pr_set" "$_pr_mark" "$_pr_chain"; then
			continue
		fi
		if prefix_apply_nft "$_pr_file" "$_pr_target" "$_pr_set"; then
			_pr_changed=1
		fi
	done
	if [ "$_pr_changed" = 1 ]; then
		if ! prefix_direct_rules_last; then
			_pr_rc=1
		fi
	fi
	release_prefix_lock
	[ "$_pr_noglob" = 1 ] && set -f || set +f
	return "$_pr_rc"
}

# A domain token safe to hand to dnsmasq. No addresses, no shell characters.
name_line_ok() {
	case "$1" in
		""|*[!A-Za-z0-9.-]*|.*|*.|-*|*-|*..*) return 1 ;;
		*.in-addr.arpa|*.ip6.arpa) return 1 ;;
		*.*) ;;
		*) return 1 ;;
	esac
	return 0
}

# Return the configured dnsmasq confdir without creating it or mutating UCI.
dnsmasq_confdir() {
	_dc_dir=$(uci -q get dhcp.@dnsmasq[0].confdir 2>/dev/null || true)
	_dc_dir=${_dc_dir%/}
	if [ -n "$_dc_dir" ]; then
		printf '%s\n' "$_dc_dir"
	else
		printf '%s\n' /etc/dnsmasq.d
	fi
}

# Check whether installed dnsmasq was built with nftset support (dnsmasq-full).
dnsmasq_supports_nftset() {
	command -v dnsmasq >/dev/null 2>&1 || return 1
	_dn_opts=$(dnsmasq --version 2>/dev/null | grep -i 'compile time options:' | head -n 1)
	[ -n "$_dn_opts" ] || return 0
	case " $_dn_opts " in
		*" no-nftset "*) return 1 ;;
		*" nftset "*) return 0 ;;
		*) return 1 ;;
	esac
}

# Write one dnsmasq conf for a name file. Direct rules are commented out
# while full-vpn mode is on, the same way user-direct.conf is.
name_write_conf() {
	_nw_dom=$1
	_nw_target=$2
	_nw_out=$3
	_nw_dns=${4:-}
	_nw_set=direct4
	if [ "$_nw_target" = vpn ]; then
		_nw_set=vpn4
		if [ -z "$_nw_dns" ]; then
			GLOBAL_DNS=""
			[ -f "$DNS_CONF" ] && . "$DNS_CONF"
			[ -n "$GLOBAL_DNS" ] || GLOBAL_DNS=$(vpn_dns 2>/dev/null)
			_nw_dns=$(printf '%s\n' "$GLOBAL_DNS" | awk 'NR==1 { print $1; exit }')
		fi
	else
		if [ -z "$_nw_dns" ]; then
			RU_DNS=""
			[ -f "$DNS_CONF" ] && . "$DNS_CONF"
			[ -n "$RU_DNS" ] || RU_DNS=$(wan_dns 2>/dev/null)
			_nw_dns=$(printf '%s\n' "$RU_DNS" | awk 'NR==1 { print $1; exit }')
		fi
	fi
	_nw_pfx=""
	[ "$_nw_target" = direct ] && [ -f "$FULL_NFT" ] && _nw_pfx="#fullvpn#"
	awk -v dns="$_nw_dns" -v nset="$_nw_set" -v lpfx="$_nw_pfx" '
		BEGIN {
			max_len = 960
			srv = ""
			nft = ""
			srv_pfx = lpfx "server="
			nft_pfx = lpfx "nftset="
			nft_suf = "/inet#fw4#" nset
		}
		NF && $0 != "" {
			d = $0
			if (dns != "") {
				cand = srv "/" d
				if (srv != "" && length(srv_pfx cand "/" dns) > max_len) {
					print srv_pfx srv "/" dns
					srv = ""
				}
				srv = srv "/" d
			}
			cand_n = nft "/" d
			if (nft != "" && length(nft_pfx cand_n nft_suf) > max_len) {
				print nft_pfx nft nft_suf
				nft = ""
			}
			nft = nft "/" d
		}
		END {
			if (dns != "" && srv != "") print srv_pfx srv "/" dns
			if (nft != "") print nft_pfx nft nft_suf
		}
	' "$_nw_dom" > "${_nw_out}.tmp.$$" && mv -f "${_nw_out}.tmp.$$" "$_nw_out"
}

# name_file:<name>|<target>|<count>|<active>  — names are not printed.
report_name_files() {
	_nf_noglob=0
	case "$-" in *f*) _nf_noglob=1 ;; esac
	set +f
	_nf_cdir=$(dnsmasq_confdir)
	for _nf in /etc/vpnsplit/name-files/*; do
		[ -f "$_nf" ] || continue
		_bn=${_nf##*/}
		case "$_bn" in *.meta) continue ;; esac
		prefix_name_ok "$_bn" || continue
		_cnt=$(awk 'NF && $0 !~ /^#/ { n++ } END { print n + 0 }' "$_nf")
		_target=direct
		_meta="/etc/vpnsplit/name-files/${_bn}.meta"
		if [ -f "$_meta" ]; then
			_mt=$(sed -n 's/^target=//p' "$_meta" | head -n 1)
			case "$_mt" in direct|vpn) _target=$_mt ;; esac
		fi
		_active=0
		[ -f "${_nf_cdir}/pilot-name-${_bn}.conf" ] && _active=1
		printf 'name_file:%s|%s|%s|%s\n' "$_bn" "$_target" "$_cnt" "$_active"
	done
	[ "$_nf_noglob" = 1 ] && set -f || set +f
}

# opkg on current OpenWrt, apk on builds that have switched. Never both.
pkg_manager() {
	if command -v opkg >/dev/null 2>&1; then
		printf '%s\n' opkg
	elif command -v apk >/dev/null 2>&1; then
		printf '%s\n' apk
	else
		printf '%s\n' none
	fi
}

# Packages the app may install. Anything else is refused.
pkg_allowed() {
	case "$1" in
		kmod-amneziawg|amneziawg-tools|luci-proto-amneziawg|amneziawg|xray-core|kmod-tun|adblock-fast|banip|https-dns-proxy|ppp-mod-pptp|kmod-gre|kmod-nf-nathelper-pptp|xl2tpd|dnsmasq-full) return 0 ;;
		*) return 1 ;;
	esac
}

DM_DL_DIR="${PILOT_DNSMASQ_DL_DIR:-/tmp/pilot-dnsmasq-dl}"
DM_BAK_DIR="${PILOT_DNSMASQ_BAK_DIR:-/tmp/pilot-dnsmasq-bak}"
DM_ETC_DHCP="${PILOT_DNSMASQ_ETC_DHCP:-/etc/config/dhcp}"
DM_ETC_CONF="${PILOT_DNSMASQ_ETC_CONF:-/etc/dnsmasq.conf}"
DM_INIT="${PILOT_DNSMASQ_INIT:-/etc/init.d/dnsmasq}"
DM_DISABLED_DIR="/etc/vpnsplit/disabled-dnsmasq"
DM_DISABLED_FLAG="/etc/vpnsplit/domain-rules-disabled"
DM_NFTSET_CACHE="/tmp/pilot-dnsmasq-nftset"

dnsmasq_dir_free_kb() {
	_df_path=$1
	[ -e "$_df_path" ] || _df_path=/
	(df -Pk "$_df_path" 2>/dev/null || df -k "$_df_path" 2>/dev/null) | awk 'NF>=5 { av=$(NF-2) } END { print av }'
}

dnsmasq_restore_config_files() {
	if [ -f "$DM_BAK_DIR/dhcp.cfg" ]; then
		cp -f "$DM_BAK_DIR/dhcp.cfg" "$DM_ETC_DHCP" 2>/dev/null || true
	fi
	if [ -f "$DM_BAK_DIR/dnsmasq.conf" ]; then
		cp -f "$DM_BAK_DIR/dnsmasq.conf" "$DM_ETC_CONF" 2>/dev/null || true
	fi
}

dnsmasq_wait_running() {
	_dw_try=0
	while [ "$_dw_try" -lt 6 ]; do
		if pidof dnsmasq >/dev/null 2>&1 || pgrep -x dnsmasq >/dev/null 2>&1; then
			return 0
		fi
		_dw_try=$((_dw_try + 1))
		[ "$_dw_try" -lt 6 ] && sleep 1
	done
	return 1
}

dnsmasq_has_pkg_file() {
	_hp_dir=$1
	_hp_pat=$2
	_hp_noglob=0
	case "$-" in *f*) _hp_noglob=1 ;; esac
	set +f
	_hp_found=0
	for _hp_f in "$_hp_dir"/$_hp_pat; do
		if [ -f "$_hp_f" ] && [ -r "$_hp_f" ]; then
			_hp_found=1
			break
		fi
	done
	[ "$_hp_noglob" = 1 ] && set -f || set +f
	[ "$_hp_found" = 1 ]
}

dnsmasq_mark_rollback() {
	if [ -d "$SAFE_DIR" ]; then
		_dm_um=$(umask)
		umask 077
		: > "$SAFE_DIR/dnsmasq-rollback"
		chmod 600 "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
		umask "$_dm_um"
	fi
}

dnsmasq_install_restore() {
	_dr_ok=0
	_dr_mgr=$(pkg_manager)
	_dr_noglob=0
	case "$-" in *f*) _dr_noglob=1 ;; esac
	set +f
	case "$_dr_mgr" in
		opkg)
			if ! dnsmasq_has_pkg_file "$DM_BAK_DIR/pkg" "*.ipk"; then
				[ "$_dr_noglob" = 1 ] && set -f || set +f
				return 1
			fi
			_dr_had_full=0
			if opkg status dnsmasq-full 2>/dev/null | grep -q '^Status: install ok installed'; then
				opkg remove dnsmasq-full >/dev/null 2>&1 && _dr_had_full=1 || true
			fi
			if opkg install --cache "$DM_BAK_DIR/pkg" dnsmasq >/dev/null 2>&1 || opkg install "$DM_BAK_DIR/pkg"/*.ipk >/dev/null 2>&1; then
				_dr_ok=1
			elif [ "$_dr_had_full" = 1 ] && dnsmasq_has_pkg_file "$DM_DL_DIR" "*dnsmasq-full*.ipk"; then
				opkg install --cache "$DM_DL_DIR" dnsmasq-full >/dev/null 2>&1 || opkg install "$DM_DL_DIR"/*.ipk >/dev/null 2>&1 || true
			fi
			;;
		apk)
			if ! dnsmasq_has_pkg_file "$DM_BAK_DIR/pkg" "*.apk"; then
				[ "$_dr_noglob" = 1 ] && set -f || set +f
				return 1
			fi
			_dr_had_full=0
			if apk info -e dnsmasq-full >/dev/null 2>&1; then
				apk del dnsmasq-full >/dev/null 2>&1 && _dr_had_full=1 || true
			fi
			if apk add --no-network "$DM_BAK_DIR/pkg"/*.apk >/dev/null 2>&1 || apk add --allow-untrusted "$DM_BAK_DIR/pkg"/*.apk >/dev/null 2>&1; then
				_dr_ok=1
			elif [ "$_dr_had_full" = 1 ] && dnsmasq_has_pkg_file "$DM_DL_DIR" "*dnsmasq-full*.apk"; then
				apk add --no-network "$DM_DL_DIR"/*.apk >/dev/null 2>&1 || apk add --allow-untrusted "$DM_DL_DIR"/*.apk >/dev/null 2>&1 || true
			fi
			;;
	esac
	[ "$_dr_noglob" = 1 ] && set -f || set +f
	dnsmasq_restore_config_files
	if ! dnsmasq_supports_nftset; then
		dnsmasq_stash_nftset_files 1
		dnsmasq_write_nftset_cache 0
	fi
	if [ -x "$DM_INIT" ]; then
		"$DM_INIT" enable >/dev/null 2>&1 || true
		"$DM_INIT" restart >/dev/null 2>&1 || "$DM_INIT" start >/dev/null 2>&1 || true
	fi
	[ "$_dr_ok" = 1 ]
}

pilot_dnsmasq_is_pilot_conf() {
	case "$1" in
		user-direct.conf|user-vpn.conf|direct-psn.conf|bypass-vpn-domains.conf|pilot-name-*.conf) return 0 ;;
		*) return 1 ;;
	esac
}

pilot_dnsmasq_has_nftset_line() {
	[ -f "$1" ] && grep -qE '^(#fullvpn#)*nftset=' "$1" 2>/dev/null
}

dnsmasq_domain_rules_disabled() {
	[ -f "$DM_DISABLED_FLAG" ]
}

dnsmasq_write_nftset_cache() {
	_dw_um=$(umask)
	umask 077
	printf '%s\n' "$1" > "${DM_NFTSET_CACHE}.$$" 2>/dev/null && mv -f "${DM_NFTSET_CACHE}.$$" "$DM_NFTSET_CACHE" 2>/dev/null || rm -f "${DM_NFTSET_CACHE}.$$"
	umask "$_dw_um"
}

dnsmasq_restart_verified() {
	if [ -x "$DM_INIT" ]; then
		"$DM_INIT" restart >/dev/null 2>&1 || "$DM_INIT" start >/dev/null 2>&1 || return 1
		dnsmasq_wait_running || return 1
	fi
	return 0
}

dnsmasq_stash_nftset_files() {
	_ds_no_restart=${1:-0}
	_ds_cdir=$(dnsmasq_confdir)
	_ds_noglob=0
	case "$-" in *f*) _ds_noglob=1 ;; esac
	set +f
	_ds_moved=0
	_ds_um=$(umask)
	if [ -d "$_ds_cdir" ]; then
		for _ds_f in "$_ds_cdir"/*.conf; do
			[ -f "$_ds_f" ] || continue
			_ds_bn=${_ds_f##*/}
			pilot_dnsmasq_is_pilot_conf "$_ds_bn" || continue
			pilot_dnsmasq_has_nftset_line "$_ds_f" || continue
			if [ ! -d "$DM_DISABLED_DIR" ]; then
				umask 077
				mkdir -p "$DM_DISABLED_DIR" 2>/dev/null || { umask "$_ds_um"; [ "$_ds_noglob" = 1 ] && set -f || set +f; return 1; }
				chmod 700 "$DM_DISABLED_DIR" 2>/dev/null || true
				umask "$_ds_um"
			fi
			mv -f "$_ds_f" "$DM_DISABLED_DIR/$_ds_bn" 2>/dev/null || { umask "$_ds_um"; [ "$_ds_noglob" = 1 ] && set -f || set +f; return 1; }
			chmod 600 "$DM_DISABLED_DIR/$_ds_bn" 2>/dev/null || true
			_ds_moved=1
		done
	fi
	_ds_has_stashed=0
	if [ -d "$DM_DISABLED_DIR" ]; then
		for _ds_sf in "$DM_DISABLED_DIR"/*.conf; do
			[ -f "$_ds_sf" ] || continue
			_ds_has_stashed=1
			break
		done
	fi
	if [ "$_ds_moved" = 1 ] || [ "$_ds_has_stashed" = 1 ]; then
		if [ ! -f "$DM_DISABLED_FLAG" ]; then
			umask 077
			: > "$DM_DISABLED_FLAG" 2>/dev/null || true
			chmod 600 "$DM_DISABLED_FLAG" 2>/dev/null || true
			umask "$_ds_um"
		fi
	fi
	[ "$_ds_noglob" = 1 ] && set -f || set +f
	if [ "$_ds_moved" = 1 ] && [ "$_ds_no_restart" != 1 ]; then
		dnsmasq_restart_verified || true
	fi
	return 0
}

dnsmasq_restore_stashed_files() {
	[ -d "$DM_DISABLED_DIR" ] || [ -f "$DM_DISABLED_FLAG" ] || return 0
	_dr_cdir=$(dnsmasq_confdir)
	_dr_noglob=0
	case "$-" in *f*) _dr_noglob=1 ;; esac
	set +f
	_dr_restored=0
	if [ -d "$DM_DISABLED_DIR" ]; then
		for _dr_sf in "$DM_DISABLED_DIR"/*.conf; do
			[ -f "$_dr_sf" ] || continue
			_dr_bn=${_dr_sf##*/}
			pilot_dnsmasq_is_pilot_conf "$_dr_bn" || continue
			if [ ! -d "$_dr_cdir" ]; then
				mkdir -p "$_dr_cdir" 2>/dev/null || { [ "$_dr_noglob" = 1 ] && set -f || set +f; return 1; }
				chmod 755 "$_dr_cdir" 2>/dev/null || true
			fi
			_dr_is_direct=0
			case "$_dr_bn" in
				user-direct.conf|bypass-vpn-domains.conf|direct-psn.conf) _dr_is_direct=1 ;;
				pilot-name-*.conf)
					_dr_nname=${_dr_bn#pilot-name-}; _dr_nname=${_dr_nname%.conf}
					[ "$(sed -n 's/^target=//p' "/etc/vpnsplit/name-files/${_dr_nname}.meta" 2>/dev/null | head -n 1)" = direct ] && _dr_is_direct=1
					;;
			esac
			if [ "$_dr_is_direct" = 1 ] && [ -f "$FULL_NFT" ]; then
				sed 's/^\(server=\)/#fullvpn#\1/; s/^\(nftset=\)/#fullvpn#\1/' "$_dr_sf" > "${_dr_sf}.tmp.$$" && mv -f "${_dr_sf}.tmp.$$" "$_dr_sf"
			elif [ "$_dr_is_direct" = 1 ]; then
				sed 's/^#fullvpn#//' "$_dr_sf" > "${_dr_sf}.tmp.$$" && mv -f "${_dr_sf}.tmp.$$" "$_dr_sf"
			fi
			mv -f "$_dr_sf" "${_dr_cdir}/${_dr_bn}" 2>/dev/null || { [ "$_dr_noglob" = 1 ] && set -f || set +f; return 1; }
			chmod 600 "${_dr_cdir}/${_dr_bn}" 2>/dev/null || true
			_dr_restored=1
		done
	fi
	[ "$_dr_noglob" = 1 ] && set -f || set +f
	if [ "$_dr_restored" = 1 ]; then
		ensure_nft_split_sets >/dev/null 2>&1 || true
		if ! command -v dnsmasq >/dev/null 2>&1 || dnsmasq --test >/dev/null 2>&1; then
			dnsmasq_restart_verified || true
		fi
	fi
	rm -f "$DM_DISABLED_FLAG" 2>/dev/null || true
	rmdir "$DM_DISABLED_DIR" 2>/dev/null || true
	return 0
}

reconcile_dnsmasq_nftset() {
	if dnsmasq_supports_nftset; then
		_rc_cur=1
	else
		_rc_cur=0
	fi
	_rc_prev=""
	[ -f "$DM_NFTSET_CACHE" ] && IFS= read -r _rc_prev < "$DM_NFTSET_CACHE" 2>/dev/null || _rc_prev=""
	[ "$_rc_prev" = "$_rc_cur" ] && return 0
	if [ "$_rc_cur" = 0 ]; then
		dnsmasq_stash_nftset_files
	else
		dnsmasq_restore_stashed_files
	fi
	dnsmasq_write_nftset_cache "$_rc_cur"
}

pkg_report_one() {
	_pkg=$1
	_mgr=$2
	_inst=0
	_ver="-"
	case "$_mgr" in
		opkg)
			_st=$(opkg status "$_pkg" 2>/dev/null)
			printf '%s\n' "$_st" | grep -q '^Status: install ok installed' && _inst=1
			_got=$(printf '%s\n' "$_st" | sed -n 's/^Version: //p' | head -n 1)
			[ -n "$_got" ] && _ver=$_got
			;;
		apk)
			if apk info -e "$_pkg" >/dev/null 2>&1; then
				_inst=1
				_got=$(apk info "$_pkg" 2>/dev/null | awk 'NR==1 { print; exit }')
				[ -n "$_got" ] && _ver=$_got
			fi
			;;
	esac
	_ver=$(printf '%s' "$_ver" | tr -d '|\r\n' | cut -c1-80)
	printf 'pkg:%s|%s|%s\n' "$_pkg" "$_inst" "$_ver"
}

# First line of a state file, or empty when the name is not safe to interpolate.
read_ifname_file() {
	_line=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' "$1" 2>/dev/null)
	if [ -z "$_line" ]; then
		return 0
	fi
	if valid_ifname "$_line"; then
		printf '%s\n' "$_line"
	else
		skip_bad_ifname "$_line"
	fi
}

migrate_legacy_force() {
	_f=$(read_ifname_file /etc/vpnsplit/force)
	case "$_f" in
		awg0|awg1)
			printf '%s\n' "$_f" > "$MIGRATED_FILE"
			rm -f /etc/vpnsplit/force
			;;
	esac
}

get_migrated_from() {
	if [ -f "$MIGRATED_FILE" ]; then
		_mf=$(read_ifname_file "$MIGRATED_FILE")
		case "$_mf" in
			awg0|awg1) printf '%s\n' "$_mf" ;;
		esac
	fi
}

ensure_backup_dir() {
	umask 077
	mkdir -p /root/pilot-backups
	chmod 700 /root/pilot-backups
}

save_backup_uci() {
	_pkg=$1
	ensure_backup_dir
	_bak="/root/pilot-backups/${_pkg}-$(date +%Y%m%d-%H%M%S).uci"
	uci export "$_pkg" > "$_bak"
	chmod 600 "$_bak"
}

valid_ipv4() {
	case "$1" in ""|*[!0-9.]*|*..*|.*|*.) return 1 ;; esac
	case "$1" in *.*.*.*.*) return 1 ;; *.*.*.*) ;; *) return 1 ;; esac
	_o1=${1%%.*}; _r1=${1#*.}
	_o2=${_r1%%.*}; _r2=${_r1#*.}
	_o3=${_r2%%.*}; _o4=${_r2#*.}
	case "$_o4" in *.*) return 1 ;; esac
	for _o in "$_o1" "$_o2" "$_o3" "$_o4"; do
		case "$_o" in ""|*[!0-9]*) return 1 ;; esac
		[ ${#_o} -le 3 ] || return 1
		[ "$_o" -le 255 ] 2>/dev/null || return 1
	done
	return 0
}

active_logical_interface() {
	_cip="${SSH_CLIENT%% *}"
	[ -z "$_cip" ] && _cip="${SSH_CONNECTION%% *}"
	[ -z "$_cip" ] && return 0
	_dev=$(ip route get "$_cip" 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n1)
	[ -z "$_dev" ] && return 0
	_act=""
	if command -v ubus >/dev/null 2>&1; then
		# One netifd snapshot. A second dump repeats the same walk.
		_dump=$(ubus call network.interface dump 2>/dev/null)
		if [ -n "$_dump" ] && command -v jsonfilter >/dev/null 2>&1; then
			_act=$(printf '%s\n' "$_dump" | jsonfilter -e "@.interface[@.l3_device='$_dev'].interface" 2>/dev/null | head -n1)
			[ -z "$_act" ] && _act=$(printf '%s\n' "$_dump" | jsonfilter -e "@.interface[@.device='$_dev'].interface" 2>/dev/null | head -n1)
		fi
	fi
	if [ -z "$_act" ]; then
		for _s in $(uci -q show network 2>/dev/null | tr -d "'" | grep '=interface$' | cut -d. -f2 | cut -d= -f1); do
			_idev=$(uci -q get "network.$_s.device" 2>/dev/null || uci -q get "network.$_s.ifname" 2>/dev/null)
			[ -z "$_idev" ] && _idev="$_s"
			if [ "$_idev" = "$_dev" ]; then _act="$_s"; break; fi
		done
	fi
	printf '%s\n' "$_act"
}

cidr_to_netmask() {
	case "$1" in
		32) echo "255.255.255.255" ;;
		31) echo "255.255.255.254" ;;
		30) echo "255.255.255.252" ;;
		29) echo "255.255.255.248" ;;
		28) echo "255.255.255.240" ;;
		27) echo "255.255.255.224" ;;
		26) echo "255.255.255.192" ;;
		25) echo "255.255.255.128" ;;
		24) echo "255.255.255.0" ;;
		23) echo "255.255.254.0" ;;
		22) echo "255.255.252.0" ;;
		21) echo "255.255.248.0" ;;
		20) echo "255.255.240.0" ;;
		19) echo "255.255.224.0" ;;
		18) echo "255.255.192.0" ;;
		17) echo "255.255.128.0" ;;
		16) echo "255.255.0.0" ;;
		12) echo "255.240.0.0" ;;
		8)  echo "255.0.0.0" ;;
		*)  ;;
	esac
}

# Unicast mDNS reverse lookup: a one-shot PTR query sent straight to each
# device's port 5353 (RFC 6762 5.5), so no multicast and no mDNS daemon on the
# router. Prints "ip name" for every device that answers within 0.8 s.
mdns_names() {
	[ $# -gt 0 ] || return 0
	lua - "$@" 2>/dev/null <<'LUA'
local nixio = require "nixio"
local function qname(ip)
  local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  local s = ""
  for _, l in ipairs({ d, c, b, a, "in-addr", "arpa" }) do s = s .. string.char(#l) .. l end
  return s .. "\0"
end
local function readname(p, i, depth)
  local out = {}
  while i <= #p do
    local len = p:byte(i)
    if len == 0 then return table.concat(out, "."), i + 1 end
    if len >= 192 then
      if depth > 8 or i + 1 > #p then return nil, i + 2 end
      local rest = readname(p, (len - 192) * 256 + p:byte(i + 1) + 1, depth + 1)
      if rest then out[#out + 1] = rest end
      return table.concat(out, "."), i + 2
    end
    out[#out + 1] = p:sub(i + 1, i + len)
    i = i + 1 + len
  end
  return nil, i
end
local function u16(p, i) return (p:byte(i) or 0) * 256 + (p:byte(i + 1) or 0) end
local function ptr(r)
  if not r or #r <= 12 then return nil end
  local i = 13
  for _ = 1, u16(r, 5) do local _, n = readname(r, i, 0); i = n + 4 end
  for _ = 1, u16(r, 7) + u16(r, 11) do
    if i + 10 > #r then return nil end
    local _, n = readname(r, i, 0); i = n
    if u16(r, i) == 12 then return (readname(r, i + 10, 0)) end
    i = i + 10 + u16(r, i + 8)
  end
end
local function now() local s, us = nixio.gettimeofday(); return s + us / 1e6 end
local sock = nixio.socket("inet", "dgram")
if not sock then os.exit(0) end
sock:setblocking(false)
local want, seen = {}, {}
local function ask()
  for ip in pairs(want) do
    if not seen[ip] then
      sock:sendto(string.char(0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0) .. qname(ip) .. "\0\12\0\1", ip, 5353)
    end
  end
end
for _, ip in ipairs(arg) do
  if qname(ip) then want[ip] = true end
end
ask()
-- A phone in power save can miss the first packet: ask the silent ones again.
local start = now()
local deadline, again = start + 0.8, start + 0.3
while true do
  if again and now() >= again then ask(); again = nil end
  local left = math.floor(((again or deadline) - now()) * 1000)
  if left <= 0 and not again then break end
  if left < 0 then left = 0 end
  local n = nixio.poll({ { fd = sock, events = nixio.poll_flags("in") } }, left)
  if n and n > 0 then
    while true do
      local r, from = sock:recvfrom(1500)
      if not r then break end
      if want[from] and not seen[from] then
        local name = ptr(r)
        if name then
          name = name:gsub("%.local$", ""):gsub("[^%w%-_ ]", "")
          if name ~= "" then seen[from] = true; print(from .. " " .. name) end
        end
      end
    end
  elseif not again then
    break
  end
end
sock:close()
LUA
}

# Ask unnamed devices for their mDNS name and remember the answers in
# /tmp (cache: key<TAB>checked_at<TAB>name, where key is mac or ip:<ip>). Each
# device is asked at most once per 15 minutes; a name it gave earlier is kept
# while it is asleep.
mdns_refresh() {
	now=$(date +%s)
	F=/etc/hotplug.d/iface/30-pc-bypass
	lan=$(uci -q get network.lan.ipaddr); lan=${lan%%/*}
	want=$({
		awk '{print "L", $3, tolower($2), $4}' /tmp/dhcp.leases
		uci -q show dhcp | awk '
			/^dhcp\.[^.=]+=host$/ { split($0, a, /[.=]/); h[a[2]]=1; next }
			/^dhcp\.[^.=]+\.(name|mac|ip)=/ {
				split($0, a, /[.=]/); v=substr($0, index($0, "=") + 1)
				gsub(/^'\''/, "", v); sub(/'\''.*$/, "", v); val[a[2] "." a[3]]=v
			}
			END { for (s in h) if (val[s ".ip"] != "") print "S", val[s ".ip"], tolower(val[s ".mac"]), val[s ".name"] }'
		ip -4 neigh show dev br-lan | awk '$2=="lladdr" && $NF=="REACHABLE" {print "N", $1, tolower($3), $NF; next} $NF=="REACHABLE" {print "NI", $1, $NF}'
		[ -f $MDNS_CACHE ] && awk -F'\t' '{print "C", $1, $2}' $MDNS_CACHE
	} 2>/dev/null | awk -v now=$now -v lan="${lan:-192.168.1.1}" '
		$1=="C" { if (now - $3 < 900) fresh[$2]=1; next }
		$1=="L" {
			if ($2 != "" && $2 != lan) { ip2mac[$2]=$3; hasname[$2]=($4 != "*" && $4 != ""); if (!hasname[$2]) want[$3]=$2 }
			next
		}
		$1=="S" {
			if ($2 != "" && $2 != lan) {
				if ($3 != "") ip2mac[$2]=$3
				if ($4 != "") hasname[$2]=1
				else { k = ($3 != "") ? $3 : ("ip:" $2); want[k]=$2 }
			}
			next
		}
		$1=="N" {
			if ($2 != "" && $2 != lan) {
				ip2mac[$2]=$3
				if (!hasname[$2]) want[$3]=$2
			}
			next
		}
		$1=="NI" { if ($2 != "" && $2 != lan) extra[$2]=1; next }
		$1=="BY" || $1=="BL" { for (i=2; i<=NF; i++) if ($i != "" && $i != lan) extra[$i]=1; next }
		END {
			for (ip in extra) {
				if (hasname[ip]) continue
				k = (ip in ip2mac) ? ip2mac[ip] : ("ip:" ip)
				if (!(k in want)) want[k]=ip
			}
			for (m in want) if (!(m in fresh)) print m, want[m]
		}')
	[ -n "$want" ] || return 0
	got=$(mdns_names $(echo "$want" | awk '{print $2}'))
	{
		echo "$want" | awk '{print "Q", $1, $2}'
		ip -4 neigh show dev br-lan | awk '$2=="lladdr" {print "N", $1, tolower($3)}'
		echo "$got" | awk 'NF>=2 {print "R", $0}'
		[ -f $MDNS_CACHE ] && awk -F'\t' '{print "C", $1, $2, $3}' $MDNS_CACHE
	} | awk -v now=$now '
		$1=="Q" { q[$2]=$3; next }
		$1=="N" { mac[$2]=$3; next }
		$1=="R" { ans[$2]=substr($0, length($1) + length($2) + 3); next }
		$1=="C" { old[$2]=substr($0, length($1) + length($2) + length($3) + 4); ts[$2]=$3 }
		END {
			for (m in q) {
				ip = q[m]
				k = (substr(m, 1, 3) == "ip:" && (ip in mac)) ? mac[ip] : m
				n = (ip in ans) ? ans[ip] : ((k in old) ? old[k] : old[m])
				out[k] = n; out_ts[k] = now
			}
			for (k in out) printf "%s\t%s\t%s\n", k, out_ts[k], out[k]
			for (m in old) if (!(m in out) && !(m in q) && now - ts[m] < 604800) printf "%s\t%s\t%s\n", m, ts[m], old[m]
		}' > $MDNS_CACHE.tmp && mv $MDNS_CACHE.tmp $MDNS_CACHE
}

# What devices say about themselves over mDNS / DNS-SD, asked the same way
# as the names: one unicast packet per device with PTR questions for the
# services that carry a model in their TXT record. With "ssdp" first, one
# UPnP M-SEARCH goes out on the LAN as well (never through the default route,
# which leads into the vpn). Prints per device
#   D <ip> <TAB> model <TAB> friendly name <TAB> services <TAB> HomeKit category
# and per UPnP answer "S <ip> <location>".
devinfo_probe() {
	lua - "$@" 2>/dev/null <<'LUA'
local nixio = require "nixio"
local function enc(name)
  local s = ""
  for l in name:gmatch("[^.]+") do s = s .. string.char(#l) .. l end
  return s .. "\0"
end
local function readname(p, i, depth)
  local out = {}
  while i <= #p do
    local len = p:byte(i)
    if len == 0 then return table.concat(out, "."), i + 1 end
    if len >= 192 then
      if depth > 8 or i + 1 > #p then return nil, i + 2 end
      local rest = readname(p, (len - 192) * 256 + p:byte(i + 1) + 1, depth + 1)
      if rest then out[#out + 1] = rest end
      return table.concat(out, "."), i + 2
    end
    out[#out + 1] = p:sub(i + 1, i + len)
    i = i + 1 + len
  end
  return nil, i
end
local function u16(p, i) return (p:byte(i) or 0) * 256 + (p:byte(i + 1) or 0) end
local function now() local s, us = nixio.gettimeofday(); return s + us / 1e6 end
-- iPhone/iPad advertise apple-mobdev2 / remotepairing (no model TXT);
-- Mac / HomePod / Apple TV put the product id in companion-link / airplay /
-- device-info. Query the phone services so kind detection still works.
local SVC = { "_services._dns-sd._udp.local", "_device-info._tcp.local", "_companion-link._tcp.local",
              "_airplay._tcp.local", "_raop._tcp.local", "_googlecast._tcp.local", "_hap._tcp.local",
              "_ipp._tcp.local", "_apple-mobdev2._tcp.local", "_remotepairing._tcp.local",
              "_miio._udp.local", "_matter._tcp.local", "_esphomelib._tcp.local" }
local query = string.char(0, 0, 0, 0, 0, #SVC, 0, 0, 0, 0, 0, 0)
for _, q in ipairs(SVC) do query = query .. enc(q) .. "\0\12\0\1" end
local ssdp = arg[1] == "ssdp"
local want, info = {}, {}
for k = ssdp and 3 or 1, #arg do
  if arg[k]:match("^%d+%.%d+%.%d+%.%d+$") then want[arg[k]] = true end
end
local sock = nixio.socket("inet", "dgram")
if not sock then os.exit(0) end
sock:setblocking(false)
local up
local MSEARCH = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: upnp:rootdevice\r\n\r\n"
if ssdp then
  -- Bound to the LAN address, the route for multicast is br-lan; nixio's
  -- multicast_if alone does not stick.
  up = nixio.socket("inet", "dgram")
  up:setblocking(false)
  up:bind(arg[2] or "192.168.1.1", 0)
  up:setopt("ip", "multicast_ttl", 2)
end
local function ask()
  for ip in pairs(want) do if not info[ip] then sock:sendto(query, ip, 5353) end end
  -- Multicast over Wi-Fi gets lost now and then: UPnP asks to send twice.
  if up then up:sendto(MSEARCH, "239.255.255.250", 1900) end
end
local function clean(s) return (s or ""):gsub("[%c|\t]", " "):sub(1, 80) end
local function txt(p, i, len)
  local t, j = {}, i
  while j < i + len do
    local l = p:byte(j) or 0
    local kv = p:sub(j + 1, j + l)
    local k, v = kv:match("^([^=]+)=(.*)$")
    if k then t[k:lower()] = v end
    j = j + 1 + l
  end
  return t
end
-- Most specific first: Apple's product id, then AirPlay, then the rest.
local PRIO = { rpmd = 1, am = 2, model = 3, md = 4, ty = 5 }
local function take(d, key, v, inst)
  if v and v ~= "" and (not d.mp or PRIO[key] < d.mp) then d.model = v; d.mp = PRIO[key] end
  if inst and inst ~= "" and not d.name then d.name = inst end
end
local function parse(r, from)
  local d = info[from] or { svc = {} }
  info[from] = d
  local i = 13
  for _ = 1, u16(r, 5) do local _, n = readname(r, i, 0); i = n + 4 end
  for _ = 1, u16(r, 7) + u16(r, 9) + u16(r, 11) do
    if i + 10 > #r then break end
    local name, n = readname(r, i, 0); i = n
    local typ, len = u16(r, i), u16(r, i + 8)
    local rd = i + 10
    name = name or ""
    if typ == 12 then
      local ptr = readname(r, rd, 0) or ""
      if name == "_services._dns-sd._udp.local" then
        local s = ptr:match("^_([%w%-]+)%._")
        if s then d.svc[s] = true end
      else
        local s = name:match("^_([%w%-]+)%._[tu][cd]p%.local$")
        if s then d.svc[s] = true end
        local inst = ptr:match("^(.-)%._[%w%-]+%._[tu][cd]p%.local$")
        if s == "raop" and inst then inst = inst:match("^[^@]+@(.+)$") or inst end
        if s == "miio" and inst then
          local m = inst:match("^([%w%-]+)_miio%d*$") or inst
          take(d, "md", m, nil)
        elseif inst and inst ~= "" and not d.name then
          d.name = inst
        end
      end
    elseif typ == 16 then
      local inst, svc = name:match("^(.-)%.(_[%w%-]+)%._[tu][cd]p%.local$")
      if svc then d.svc[svc:sub(2)] = true end
      local t = txt(r, rd, len)
      if svc == "_companion-link" then take(d, "rpmd", t.rpmd or t.model, inst)
      elseif svc == "_raop" then take(d, "am", t.am or t.model, inst and (inst:match("^[^@]+@(.+)$") or inst))
      elseif svc == "_airplay" then take(d, "model", t.model or t.am, inst)
      elseif svc == "_device-info" then take(d, "model", t.model, inst)
      elseif svc == "_googlecast" then take(d, "md", t.md, t.fn or inst)
      elseif svc == "_hap" then take(d, "md", t.md, inst); d.ci = d.ci or t.ci
      elseif svc == "_ipp" then take(d, "ty", t.ty, inst)
      elseif svc == "_miio" or svc == "_matter" or svc == "_esphomelib" then
        take(d, "md", t.md or t.model or t.board, inst)
      end
    end
    i = rd + len
  end
end
ask()
local start = now()
local deadline, again = start + (ssdp and 1.6 or 1.0), start + 0.3
while true do
  if again and now() >= again then ask(); again = nil end
  local left = math.floor(((again or deadline) - now()) * 1000)
  if left <= 0 and not again then break end
  if left < 0 then left = 0 end
  local fds = { { fd = sock, events = nixio.poll_flags("in") } }
  if up then fds[2] = { fd = up, events = nixio.poll_flags("in") } end
  nixio.poll(fds, left)
  while true do
    local r, from = sock:recvfrom(9000)
    if not r then break end
    if want[from] and #r > 12 then parse(r, from) end
  end
  while up do
    local r, from = up:recvfrom(4000)
    if not r then break end
    local loc = r:match("\n[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:%s*(http://[%d%.]+:?%d*/[^\r\n]*)")
    if loc and loc:match("^http://([%d%.]+)") == from then print("S " .. from .. " " .. loc) end
  end
end
for ip, d in pairs(info) do
  local s = {}
  for k in pairs(d.svc) do s[#s + 1] = k end
  table.sort(s)
  print("D " .. ip .. "\t" .. clean(d.model) .. "\t" .. clean(d.name) .. "\t" .. table.concat(s, ","):sub(1, 200) .. "\t" .. clean(d.ci))
end
LUA
}

# BEGIN same_device_http
# Print the URL only when it is http (no userinfo, no redirect target) and its
# host is exactly the device address: literal IPv4, or IPv6 without a zone id.
# Hostnames, leading zeros, decimal IPs and any other address are rejected.
same_device_http() {
	printf '%s\t%s\n' "$1" "$2" | awk -F'\t' '
	function bad() { exit }
	function dec_ok(s) {
		if (s !~ /^[0-9]+$/) return 0
		if (length(s) > 1 && substr(s, 1, 1) == "0") return 0
		if (length(s) > 3) return 0
		return (s + 0) <= 255
	}
	function is_v4(s, n, a, i) {
		if (s ~ /[^0-9.]/) return 0
		n = split(s, a, ".")
		if (n != 4) return 0
		for (i = 1; i <= 4; i++) if (!dec_ok(a[i])) return 0
		return 1
	}
	function is_v6(s) {
		if (s ~ /%/ || s ~ /[.]/) return 0
		if (s !~ /^[0-9A-Fa-f:]+$/) return 0
		if (s !~ /:/) return 0
		return split(s, a, ":") <= 8
	}
	function path_ok(tail, slash, port) {
		if (substr(tail, 1, 1) == ":") {
			slash = index(tail, "/")
			if (slash < 3) bad()
			port = substr(tail, 2, slash - 2)
			if (port !~ /^[1-9][0-9]{0,4}$/ || port + 0 > 65535) bad()
			tail = substr(tail, slash)
		}
		if (tail !~ /^\/[A-Za-z0-9._~!$&()*+,;=%\/?-]*$/) bad()
	}
	{
		url = $1; ip = $2
		if (url !~ /^http:\/\//) bad()
		if (url ~ /[#@ \t\r\n\\]/) bad()
		rest = substr(url, 8)
		if (substr(rest, 1, 1) == "[") {
			br = index(rest, "]")
			if (br < 3) bad()
			inner = substr(rest, 2, br - 2)
			if (tolower(inner) != tolower(ip) || !is_v6(inner)) bad()
			path_ok(substr(rest, br + 1))
		} else {
			if (ip ~ /:/) bad()
			slash = index(rest, "/")
			if (slash < 2) bad()
			hostport = substr(rest, 1, slash - 1)
			colon = index(hostport, ":")
			if (colon > 0) {
				host = substr(hostport, 1, colon - 1)
				path_ok(substr(rest, colon))
			} else {
				host = hostport
				path_ok(substr(rest, slash))
			}
			if (host != ip || !is_v4(host)) bad()
		}
		printf "%s\n", url
	}'
}
# END same_device_http

# Description XML for one SSDP answer. The URL must already be that device
# literal address. curl is not allowed to follow a redirect; the body is cut
# off at 64 KiB while it is still streaming.
fetch_upnp_description() {
	ip=$1
	loc=$(same_device_http "$2" "$ip")
	[ -n "$loc" ] || return 0
	curl -s -m 2 --max-redirs 0 --proto "=http" --proto-redir "=http" --path-as-is "$loc" 2>/dev/null | head -c 65536 | tr -d "\r\n\t"
}

# Model and kind of each device, cached in /tmp like the mDNS names:
#   key <TAB> checked_at <TAB> model <TAB> friendly name <TAB> services <TAB>
#   homekit category <TAB> upnp manufacturer <TAB> upnp model <TAB> upnp type
#   <TAB> upnp icon URL (only an http URL on that device address; may be empty)
# (key is mac when known, or ip:<ip> for IP-only devices).
# A device is asked again after a day, a silent one after an hour; the UPnP
# search runs at most every 6 hours.
devinfo_refresh() {
	now=$(date +%s)
	_di_lock=/tmp/pilot-devinfo.lock
	if ! mkdir "$_di_lock" 2>/dev/null; then
		_di_then=$(date -r "$_di_lock" +%s 2>/dev/null || echo "$now")
		if [ $((now - _di_then)) -gt 20 ]; then
			rmdir "$_di_lock" 2>/dev/null || true
			mkdir "$_di_lock" 2>/dev/null || return 0
		else
			return 0
		fi
	fi
	F=/etc/hotplug.d/iface/30-pc-bypass
	lan=$(uci -q get network.lan.ipaddr)
	lan=${lan%%/*}
	due=$({
		awk '{print "L", $3, tolower($2)}' /tmp/dhcp.leases
		ip -4 neigh show dev br-lan | awk '$2=="lladdr" && $4=="REACHABLE" {print "N", $1, tolower($3)}'
		[ -f $DEVINFO ] && awk -F'\t' '{print "C", $1, $2, ($3 $5 $7 != "") ? 1 : 0}' $DEVINFO
	} 2>/dev/null | awk -v now=$now -v lan="${lan:-192.168.1.1}" '
		$1=="C" { if (now - $3 < ($4 ? 86400 : 900)) fresh[$2]=1; next }
		$1=="L" || $1=="N" { if ($2 != "" && $2 != lan && $3 != "") { ip2mac[$2]=$3; ip[$3]=$2 }; next }
		END {
			for (m in ip) if (!(m in fresh)) print m, ip[m]
		}')
	ssdp=""
	at=$(cat /tmp/pilot-ssdp-at 2>/dev/null)
	if [ $((now - ${at:-0})) -ge 21600 ]; then ssdp=1; echo $now > /tmp/pilot-ssdp-at; fi
	if [ -z "$due" ] && [ -z "$ssdp" ]; then
		rmdir "$_di_lock" 2>/dev/null || true
		return 0
	fi
	got=$(devinfo_probe ${ssdp:+ssdp ${lan:-192.168.1.1}} $(echo "$due" | awk '{print $2}'))
	# UPnP descriptions: only an http URL whose host is the answering address.
	up=$(echo "$got" | awk '$1=="S" {print $2, $3}' | sort -u -k1,1 | while read -r ip loc; do
		x=$(fetch_upnp_description "$ip" "$loc")
		[ -n "$x" ] || continue
		tag() { echo "$x" | sed -n "s:.*<$1>\([^<]*\)</$1>.*:\1:p" | head -1 | tr -d '|' | cut -c1-60; }
		raw=$(echo "$x" | sed -n 's:.*<[Ii][Cc][Oo][Nn]>.*<[Uu][Rr][Ll]>\([^<]*\)</[Uu][Rr][Ll]>.*:\1:p' | head -1 | tr -d '|' | cut -c1-200)
		case "$raw" in
			(/*) raw="http://${ip}${raw}" ;;
			(http://*) ;;
			(*) raw="" ;;
		esac
		icon=$(same_device_http "$raw" "$ip")
		printf 'U\t%s\t%s\t%s\t%s\t%s\n' "$ip" "$(tag manufacturer)" "$(tag modelName)" "$(tag deviceType | sed 's/.*:device:\([^:]*\).*/\1/')" "$icon"
	done)
	{
		echo "$due" | awk 'NF==2 {printf "Q\t%s\t%s\n", $1, $2}'
		ip -4 neigh show dev br-lan | awk '$2=="lladdr" {printf "N\t%s\t%s\n", $1, tolower($3)}'
		echo "$got" | awk '$1=="D" {sub(/^D /, ""); print "D\t" $0}'
		echo "$up"
		[ -f $DEVINFO ] && sed 's/^/C\t/' $DEVINFO
	} 2>/dev/null | awk -F'\t' -v OFS='\t' -v now=$now '
		$1=="Q" { q[$2]=$3; next }
		$1=="N" { mac[$2]=$3; next }
		$1=="D" { d[$2]=$3 OFS $4 OFS $5 OFS $6; next }
		$1=="U" { u[$2]=$3 OFS $4 OFS $5 OFS $6; next }
		$1=="C" { old[$2]=$4 OFS $5 OFS $6 OFS $7; oldu[$2]=$8 OFS $9 OFS $10 OFS $11; ts[$2]=$3; next }
		END {
			for (ip in u) {
				k = (ip in mac) ? mac[ip] : ("ip:" ip)
				if (!(k in q)) q[k]=ip
			}
			for (ip in d) {
				k = (ip in mac) ? mac[ip] : ("ip:" ip)
				if (!(k in q)) q[k]=ip
			}
			for (m in q) {
				ip=q[m]
				k = (substr(m, 1, 3) == "ip:" && (ip in mac)) ? mac[ip] : m
				a = (ip in d) ? d[ip] : ((k in old) ? old[k] : ((m in old) ? old[m] : OFS OFS OFS))
				b = (ip in u) ? u[ip] : ((k in oldu) ? oldu[k] : ((m in oldu) ? oldu[m] : OFS OFS OFS))
				out_a[k]=a; out_b[k]=b; out_ts[k]=now
			}
			for (k in out_a) print k, out_ts[k], out_a[k], out_b[k]
			for (m in old) if (!(m in out_a) && !(m in q) && now - ts[m] < 604800) print m, ts[m], old[m], oldu[m]
		}' > "$DEVINFO.tmp.$$" && mv -f "$DEVINFO.tmp.$$" "$DEVINFO" || rm -f "$DEVINFO.tmp.$$"
	rmdir "$_di_lock" 2>/dev/null || true
}

# Parse once, rejecting ambiguous consumed fields before any privileged writes.
# Match AWGConfig: LF/CRLF, UTF-8/UTF-16 BOM, ASCII space/tab around '=', exact recognized keys.
parse_awg() {
	_pa_mode="utf8"
	_pa_head=$(dd if="$1" bs=1 count=4 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \t\r\n')
	case "$_pa_head" in
		fffe*) _pa_mode="utf16le" ;;
		feff*) _pa_mode="utf16be" ;;
		*)
			if tr -d '\000' < "$1" 2>/dev/null | wc -c | awk -v orig="$(wc -c < "$1" 2>/dev/null || echo 0)" '{exit ($1 + 0 < orig + 0) ? 0 : 1}'; then
				_pa_mode=$(dd if="$1" bs=1 count=2 2>/dev/null | od -An -tx1 2>/dev/null | awk '{ if ($2 == "00" && $1 != "00") print "utf16le"; else if ($1 == "00" && $2 != "00") print "utf16be"; else print "utf16le" }')
			fi
			;;
	esac
	{
		if [ "$_pa_mode" = "utf8" ]; then
			cat "$1"
		else
			od -An -tx1 -v "$1" 2>/dev/null | LC_ALL=C awk -v mode="$_pa_mode" '
				BEGIN {
					for (i = 0; i < 128; i++) ch[sprintf("%02x", i)] = sprintf("%c", i)
					pair = 0; have_prev = 0
				}
				{
					for (i = 1; i <= NF; i++) {
						b = tolower($i)
						if (!have_prev) { prev = b; have_prev = 1; continue }
						lo = (mode == "utf16le") ? prev : b
						hi = (mode == "utf16le") ? b : prev
						have_prev = 0
						pair++
						if (pair == 1 && ((prev == "ff" && b == "fe") || (prev == "fe" && b == "ff"))) continue
						if (hi == "00" && (lo in ch)) printf "%s", ch[lo]
						else printf "?"
					}
				}
			'
		fi
	} | LC_ALL=C awk '
		BEGIN {
			n=split("PrivateKey Address Endpoint PublicKey PresharedKey MTU ListenPort DNS Jc Jmin Jmax S1 S2 S3 S4 H1 H2 H3 H4 I1 I2 I3 I4 I5 HeaderProtectionKey ContentPaddingAddition RekeyAfterTime RekeyTimeout RejectAfterTime KeepaliveTimeout MaxHandshakeAttempts PersistentKeepalive", order, " ")
			for(i=1;i<=n;i++) known[order[i]]=1
			split("PrivateKey PublicKey PresharedKey HeaderProtectionKey", keys, " ")
			for(i in keys) is_key[keys[i]]=1
			split("Jc Jmin Jmax S1 S2 S3 S4 H1 H2 H3 H4 RekeyAfterTime RekeyTimeout RejectAfterTime KeepaliveTimeout MaxHandshakeAttempts PersistentKeepalive ContentPaddingAddition", nums, " ")
			for(i in nums) is_num[nums[i]]=1
		}
		NR == 1 { sub(/^\357\273\277/, "") }
		{ sub(/\r$/, ""); line=$0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
		  if (line ~ /^[#;]/) {
		    if (line ~ /[$][(]|`/) { bad=1; next }
		    next
		  }
		  if (line ~ /[$][(]|`/) { bad=1; next }
		  eq=index(line,"="); if (!eq) next
		  k=substr(line,1,eq-1); sub(/[ \t]+$/, "", k)
		  kn=tolower(k); gsub(/[-_]/, "", kn)
		  if (kn ~ /^(postup|preup|postdown|predown|exec|execute|command|script|hook)$/) {
		    printf "forbidden command directive: %s\n", k > "/dev/stderr"
		    bad=1
		    next
		  }
		  if (!(k in known)) next
		  v=substr(line,eq+1); sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
		  if (k ~ /^I[1-5]$/ && v == "") next
		  if (v ~ /[^ -~]/ || (k != "Address" && k in seen)) { bad=1; next }
		  fmt_ok=1
		  if (k in is_key) {
		    if (v !~ /^[A-Za-z0-9+\/=]+$/) fmt_ok=0
		  } else if (k in is_num) {
		    if (v !~ /^[0-9]+(-[0-9]+)?$/) fmt_ok=0
		  } else if (k ~ /^I[1-5]$/) {
		    if (v !~ /^([ ]*([<]b 0x[0-9a-fA-F]+[>]|[<]r[dc]? [0-9]+[>]|[<]t[>]|[<]c[>])[ ]*)+$/) fmt_ok=0
		  } else if (k == "MTU") {
		    if (v !~ /^[0-9]+$/ || (v + 0) < 576 || (v + 0) > 9200) fmt_ok=0
		  } else if (k == "ListenPort") {
		    if (v !~ /^[0-9]+$/ || (v + 0) < 1 || (v + 0) > 65535) fmt_ok=0
		  } else if (k == "DNS") {
		    if (v !~ /^[0-9a-fA-F.: ,]+$/) fmt_ok=0
		  } else if (k == "Address") {
		    if (v !~ /^[0-9a-fA-F.:\/ ,]+$/) fmt_ok=0
		  } else if (k == "Endpoint") {
		    if (v !~ /^[A-Za-z0-9.:\[\]-]+$/) fmt_ok=0
		  }
		  if (!fmt_ok) {
		    printf "invalid format for %s\n", k > "/dev/stderr"
		    bad=1
		    next
		  }
		  if (k == "Address" && k in seen && values[k] != "") {
		    values[k]=values[k] ", " v
		  } else {
		    seen[k]=1; values[k]=v
		  }
		}
		END { if (bad) exit 1; for(i=1;i<=n;i++) if(order[i] in seen) printf "%s\t%s\n", order[i], values[order[i]] }
	'
}

# CFG is an immutable parsed snapshot, not another read of the input file.
kv() {
	printf '%s\n' "$CFG" | awk -F'\t' -v key="$1" '$1 == key {sub(/^[^\t]*\t/, ""); print; exit}'
}

uci_set_safe() {
	# $1: option path, $2: value (direct argv avoids eval injection)
	uci set "$1=$2"
}

valid_endpoint() {
	# awk -v interprets backslash escapes. Reject them before crossing that
	# representation boundary, not only after awk has decoded the value.
	case "$1" in ""|*[!A-Za-z0-9.:\[\]-]*) return 1 ;; esac
	case "$1" in
		\[*\]:*)
			_ve_h=${1%%\]:*}
			_ve_h=${_ve_h#\[}
			_ve_p=${1##*:}
			case "$_ve_p" in ""|*[!0-9]*) return 1 ;; esac
			[ ${#_ve_p} -le 5 ] && [ "$_ve_p" -ge 1 ] && [ "$_ve_p" -le 65535 ] 2>/dev/null || return 1
			valid_ipv6 "$_ve_h" || return 1
			# Reject unspecified (::) and loopback (::1) IPv6 endpoints.
			LC_ALL=C awk -v ip="$_ve_h" 'BEGIN {
				split(ip, halves, "::")
				n1 = split(halves[1], left, ":")
				n2 = (length(halves) > 1) ? split(halves[2], right, ":") : 0
				for (i = 1; i <= n1; i++) if (left[i] != "") seg[++k] = left[i]
				if (length(halves) > 1) {
					missing = 8 - (n1 + n2)
					if (halves[1] == "") missing++
					if (halves[2] == "") missing++
					for (i = 1; i <= missing; i++) seg[++k] = "0"
				}
				for (i = 1; i <= n2; i++) if (right[i] != "") seg[++k] = right[i]
				all_zero = 1; last_one = 1
				for (i = 1; i <= k; i++) {
					v = seg[i] + 0
					is_hex_zero = (seg[i] ~ /^0+$/)
					is_hex_one = (seg[i] ~ /^0*1$/)
					if (!is_hex_zero) all_zero = 0
					if (i < k && !is_hex_zero) last_one = 0
					if (i == k && !is_hex_one) last_one = 0
				}
				if (all_zero || last_one) exit 1
			}'
			return $?
			;;
	esac
	LC_ALL=C awk -v ep="$1" 'BEGIN {
		n=split(ep,p,":"); if(n!=2 || p[2]!~/^[0-9]+$/ || length(p[2])>5 || p[2]+0<1 || p[2]+0>65535) exit 1
		h=p[1]; if(length(h)<1 || length(h)>253) exit 1
		n=split(h,a,/[.]/)
		if(h ~ /^[0-9.]+$/) { if(n!=4) exit 1; for(i=1;i<=n;i++) if(a[i]!~/^[0-9]+$/ || length(a[i])>3 || a[i]+0>255) exit 1 }
		else { sub(/[.]$/, "", h); n=split(h,a,/[.]/); for(i=1;i<=n;i++) if(length(a[i])<1 || length(a[i])>63 || a[i]!~/^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$/) exit 1 }
	}'
}

# ---- per-device limits ------------------------------------------------------
# /etc/vpnsplit/device-rules, one line per device (TAB-separated):
#   mac  down_kbit  up_kbit  daily_min  cutoff  schedule  TZ-spec  IANA-label
#   0 = no limit; cutoff HH:MM (internet off from then to midnight) or -;
#   schedule "12345@07:00-21:00;67@09:00-23:00" (ISO weekdays, allowed
#   windows; outside them internet is off) or -.
# Enforced in a table of its own, "netdev pilot_ctl", hooked to br-lan before
# the flowtable: offloaded connections are limited too, fw4 reloads leave it
# alone, and nothing in table inet fw4 (VPN marks, DNS rules, IoT QoS) changes.
# Traffic to the router and inside the LAN is never touched.

# Dotted IPv4 netmask → prefix length (BusyBox ash; octets 255…0 only).
mask2cidr() {
	c=0
	oifs=$IFS; IFS=.
	# shellcheck disable=SC2086
	set -- $1
	IFS=$oifs
	for o; do
		case "$o" in
			255) c=$((c + 8)) ;;
			254) c=$((c + 7)); break ;;
			252) c=$((c + 6)); break ;;
			248) c=$((c + 5)); break ;;
			240) c=$((c + 4)); break ;;
			224) c=$((c + 3)); break ;;
			192) c=$((c + 2)); break ;;
			128) c=$((c + 1)); break ;;
			0) break ;;
			*) echo 24; return ;;
		esac
	done
	echo "$c"
}

# Prefix length → dotted IPv4 netmask.
cidr2mask() {
	n=$1
	[ -n "$n" ] || n=24
	m=""
	i=0
	while [ "$i" -lt 4 ]; do
		if [ "$n" -ge 8 ]; then o=255; n=$((n - 8))
		elif [ "$n" -gt 0 ]; then o=$((256 - (1 << (8 - n)))); n=0
		else o=0; fi
		[ -n "$m" ] && m="$m."
		m="$m$o"
		i=$((i + 1))
	done
	echo "$m"
}

# $1=ip $2=mask → network address (octet-wise AND).
ip_and_mask() {
	ip=$1; mask=$2
	oifs=$IFS; IFS=.
	# shellcheck disable=SC2086
	set -- $ip; ia=$1; ib=$2; ic=$3; id=$4
	# shellcheck disable=SC2086
	set -- $mask; ma=$1; mb=$2; mc=$3; md=$4
	IFS=$oifs
	echo "$((ia & ma)).$((ib & mb)).$((ic & mc)).$((id & md))"
}

# LAN IPv4 as network/CIDR from UCI (ipaddr[/prefix] + netmask). No hard-coded /24.
lan_v4_cidr() {
	addr=$(uci -q get network.lan.ipaddr)
	if [ -z "$addr" ]; then echo "192.168.1.0/24"; return; fi
	case "$addr" in
	*/*)
		ip=${addr%%/*}
		pfx=${addr#*/}
		mask=$(cidr2mask "$pfx")
		;;
	*)
		ip=$addr
		mask=$(uci -q get network.lan.netmask)
		[ -n "$mask" ] || mask=255.255.255.0
		pfx=$(mask2cidr "$mask")
		;;
	esac
	net=$(ip_and_mask "$ip" "$mask")
	echo "${net}/${pfx}"
}

# The table as an idempotent nft script: re-running it replaces the rules and
# keeps the "off" set (its members are the cron tick's business).
ctl_nft() {
	net=$(lan_v4_cidr)
	echo "# Managed by RouterPilot: per-device speed limits, schedules and daily time."
	echo "# Remove this file and the table (nft delete table netdev pilot_ctl) to lift them."
	echo "add table netdev pilot_ctl"
	echo "add set netdev pilot_ctl off { type ether_addr; }"
	echo 'add chain netdev pilot_ctl up { type filter hook ingress device "br-lan" priority -150; policy accept; }'
	echo 'add chain netdev pilot_ctl down { type filter hook egress device "br-lan" priority -150; policy accept; }'
	echo "flush chain netdev pilot_ctl up"
	echo "flush chain netdev pilot_ctl down"
	echo "add rule netdev pilot_ctl up meta protocol != { ip, ip6 } return"
	echo "add rule netdev pilot_ctl up ip daddr { $net, 224.0.0.0/4, 255.255.255.255 } return"
	echo "add rule netdev pilot_ctl up ip6 daddr { fe80::/10, ff00::/8 } return"
	echo "add rule netdev pilot_ctl up ether saddr @off counter drop"
	echo "add rule netdev pilot_ctl down meta protocol != { ip, ip6 } return"
	echo "add rule netdev pilot_ctl down ip saddr $net return"
	echo "add rule netdev pilot_ctl down ip6 saddr fe80::/10 return"
	echo "add rule netdev pilot_ctl down ether daddr @off counter drop"
	# Rates in bytes/s; the bucket holds a quarter second, at least 64 KB.
	awk -F'\t' 'NF >= 6 {
		m=$1; d=$2 * 125; u=$3 * 125
		if (u > 0) { b = u / 4; if (b < 65536) b = 65536; printf "add rule netdev pilot_ctl up ether saddr %s limit rate over %d bytes/second burst %d bytes drop\n", m, u, b }
		if (d > 0) { b = d / 4; if (b < 65536) b = 65536; printf "add rule netdev pilot_ctl down ether daddr %s limit rate over %d bytes/second burst %d bytes drop\n", m, d, b }
		if ($4 > 0) printf "add rule netdev pilot_ctl up ether saddr %s counter comment \"use\"\n", m
	}' $CTL_RULES 2>/dev/null
}

# Freeze the timezone of legacy rules before the router's own zone can change.
# New rules use a self-contained TZif file, so DST works with the app closed.
ctl_migrate_zones() {
	[ -s "$CTL_RULES" ] || return 0
	awk -F'\t' 'NF>=6 && NF<8 {old=1} END {exit !old}' "$CTL_RULES" || return 0
	oldtz=$(tr -d '\r\n\t ' < /etc/TZ 2>/dev/null)
	[ -n "$oldtz" ] || oldtz=UTC0
	awk -F'\t' -v OFS='\t' -v tz="$oldtz" 'NF>=6 && NF<8 {$7=tz; $8="-"} {print}' "$CTL_RULES" > "$CTL_RULES.zones" && mv "$CTL_RULES.zones" "$CTL_RULES"
}

# Who is off right now and why. With "count", a device that sent more than
# 20 KB since the last tick is charged one minute of its daily time.
# Prints "mac used_min reason" for every device with rules; reason is
# quota | cutoff | schedule | "" (online).
ctl_eval() {
	count=$1
	ctl_migrate_zones
	{
		awk -F'\t' 'NF>=6 {print ($7 == "" ? "-" : $7)}' "$CTL_RULES" 2>/dev/null | sort -u | while IFS= read -r zone; do
			if [ "$zone" = - ]; then clock=$(date '+%Y%m%d %u %H%M'); else clock=$(TZ="$zone" date '+%Y%m%d %u %H%M'); fi
			printf 'T %s %s\n' "$zone" "$clock"
		done
		awk -F'\t' 'NF >= 6 {print "R", $1, $4, $5, $6, ($7 == "" ? "-" : $7)}' $CTL_RULES 2>/dev/null
		[ -f $CTL_STATE ] && sed 's/^/S /' $CTL_STATE
		nft list chain netdev pilot_ctl up 2>/dev/null | awk '/comment "use"/ {
			for (i = 1; i <= NF; i++) { if ($i == "saddr") m = $(i + 1); if ($i == "bytes") b = $(i + 1) }
			print "B", m, b }'
	} | awk -v count="$count" -v state=$CTL_STATE.new '
		function hhmm(s) { gsub(":", "", s); return s + 0 }
		function inwin(sched, dow, hm,   n, a, i, p, t) {
			n = split(sched, a, ";")
			for (i = 1; i <= n; i++) {
				p = index(a[i], "@"); if (!p) continue
				split(substr(a[i], p + 1), t, "-")
				if (index(substr(a[i], 1, p - 1), dow) && hm >= hhmm(t[1]) && hm < hhmm(t[2])) return 1
			}
			return 0
		}
		$1 == "T" { dates[$2]=$3; weekdays[$2]=$4; times[$2]=$5+0; next }
		$1 == "R" { n++; mac[n] = $2; daily[$2] = $3; cut[$2] = $4; sch[$2] = $5; zones[$2]=$6; next }
		$1 == "S" { sday[$2] = $3; sused[$2] = $4; slast[$2] = $5; next }
		$1 == "B" { bytes[$2] = $3; next }
		END {
			for (i = 1; i <= n; i++) {
				m = mac[i]
				z=zones[m]; day=dates[z]; dow=weekdays[z]; hm=times[z]
				used = (sday[m] == day) ? sused[m] + 0 : 0
				last = slast[m] + 0; b = bytes[m] + 0
				if (count && b >= last && b - last > 20000) used++
				if (count || !(m in slast)) last = b
				why = ""
				if (!(z in dates)) why = "clock"
				else if (daily[m] > 0 && used >= daily[m]) why = "quota"
				else if (cut[m] != "-" && hm >= hhmm(cut[m])) why = "cutoff"
				else if (sch[m] != "-" && !inwin(sch[m], dow, hm)) why = "schedule"
				print m, day, used, last > state
				print m, used, why
			}
			close(state)
		}'
	mv $CTL_STATE.new $CTL_STATE 2>/dev/null
}

# Makes the "off" set match ctl_eval in one transaction.
ctl_sync() {
	want=$(echo "$1" | awk '$3 != "" {print $1}' | sort | tr '\n' ' ' | sed 's/ *$//')
	have=$(nft list set netdev pilot_ctl off 2>/dev/null | tr -d '\n\t' | sed -n 's/.*elements = {\([^}]*\)}.*/\1/p' | tr -d ' ' | tr ',' '\n' | sort | tr '\n' ' ' | sed 's/ *$//')
	[ "$want" = "$have" ] && return 0
	{
		echo "flush set netdev pilot_ctl off"
		[ -n "$want" ] && echo "add element netdev pilot_ctl off { $(echo $want | sed 's/ /, /g') }"
	} | nft -f -
}

# Rewrites the persistent table file, loads it, puts the cron tick in or out.
ctl_apply() {
	if [ -s $CTL_RULES ]; then
		mkdir -p ${CTL_NFT%/*}
		ctl_nft > $CTL_NFT.tmp && mv $CTL_NFT.tmp $CTL_NFT
		nft -f $CTL_NFT || return 1
		ctl_sync "$(ctl_eval)"
	else
		rm -f $CTL_NFT $CTL_STATE
		nft list table netdev pilot_ctl >/dev/null 2>&1 && nft delete table netdev pilot_ctl
	fi
	need=$(awk -F'\t' 'NF >= 6 && ($4 > 0 || $5 != "-" || $6 != "-") {print 1; exit}' $CTL_RULES 2>/dev/null)
	touch $CRON
	if [ -n "$need" ]; then
		grep -q '# pilot-ctl' $CRON || { echo "* * * * * PILOT_CLIENT=cron sh /etc/vpnsplit/pilot.sh ctl-tick count # pilot-ctl" >> $CRON; /etc/init.d/cron restart >/dev/null 2>&1; }
	elif grep -q '# pilot-ctl' $CRON; then
		sed -i '/# pilot-ctl/d' $CRON
		/etc/init.d/cron restart >/dev/null 2>&1
	fi
	return 0
}

# Drop a LAN device's external flows. Established connections are pinned by
# conntrack + flow offload and would otherwise keep the old path (or keep
# working after a block) until they end on their own. LAN-local flows stay.
drop_flows() {
	dip=$1
	dropped=0
	command -v conntrack >/dev/null 2>&1 || { echo 0; return; }
	for d in $(conntrack -L 2>/dev/null | grep -E "src=$dip " | awk '{for(i=1;i<=NF;i++) if($i ~ /^dst=/){sub("dst=","",$i); print $i; break}}' | sort -u); do
		case "$d" in 192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|224.*|239.*|255.*) continue ;; esac
		n=$(conntrack -D -s "$dip" -d "$d" 2>&1 | grep -oE '[0-9]+ flow entries' | grep -oE '[0-9]+')
		dropped=$((dropped + ${n:-0}))
	done
	echo $dropped
}

# Drop external conntrack flows for all non-bypassed LAN clients when switching
# routing mode (e.g. "everything through VPN" vs split vpn), so offloaded
# connections to local / direct-list sites switch immediately.
drop_lan_flows() {
	command -v conntrack >/dev/null 2>&1 || return 0
	F=/etc/hotplug.d/iface/30-pc-bypass
	BY=$(_pilot_extract_bypass_ips "$F")
	for s in $(conntrack -L 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i ~ /^src=(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.)/){sub("src=","",$i); print $i; break}}' | sort -u); do
		case " $BY " in *" $s "*) continue ;; esac
		drop_flows "$s" >/dev/null 2>&1
	done
	ip route flush cache 2>/dev/null || true
}

# Template for /etc/vpnsplit/zapret-lastresort.sh:
# Start zapret2 when mode is wan (or failover state=wan).
# In any other mode (awg0, awg1, auto, full, direct), keep zapret2 stopped and disabled.
ensure_zapret_lastresort() {
	mkdir -p /etc/vpnsplit 2>/dev/null || return 0
	[ -w /etc/vpnsplit ] || return 0
	_zlr_tmp="/tmp/zapret-lastresort.$$"
	cat > "$_zlr_tmp" << 'EOF'
#!/bin/sh
STATE="${1:-$(cat /tmp/vpnsplit.active 2>/dev/null)}"
FORCED="$(cat /etc/vpnsplit/force 2>/dev/null | tr -d ' \t\r\n')"
ZAPRET_INIT=/etc/init.d/zapret2

[ -x "$ZAPRET_INIT" ] || exit 0

running() {
	pidof nfqws2 >/dev/null 2>&1
}

if [ "$FORCED" = "wan" ] || [ "$STATE" = "wan" ]; then
	modprobe nfnetlink_queue 2>/dev/null || true
	modprobe nft_queue 2>/dev/null || true
	"$ZAPRET_INIT" enabled >/dev/null 2>&1 || "$ZAPRET_INIT" enable >/dev/null 2>&1 || true
	if ! running; then
		logger -t vpnsplit "zapret-lastresort: state=$STATE, force=$FORCED -> starting zapret2"
		"$ZAPRET_INIT" start >/dev/null 2>&1 || "$ZAPRET_INIT" restart >/dev/null 2>&1 || true
	fi
else
	if running; then
		logger -t vpnsplit "zapret-lastresort: state=$STATE, force=$FORCED -> stopping zapret2"
		"$ZAPRET_INIT" stop >/dev/null 2>&1 || true
	fi
	"$ZAPRET_INIT" enabled >/dev/null 2>&1 && "$ZAPRET_INIT" disable >/dev/null 2>&1 || true
fi
EOF
	if [ ! -x /etc/vpnsplit/zapret-lastresort.sh ] || ! cmp -s "$_zlr_tmp" /etc/vpnsplit/zapret-lastresort.sh 2>/dev/null; then
		mv -f "$_zlr_tmp" /etc/vpnsplit/zapret-lastresort.sh 2>/dev/null || rm -f "$_zlr_tmp"
		chmod 755 /etc/vpnsplit/zapret-lastresort.sh 2>/dev/null || true
	else
		rm -f "$_zlr_tmp"
	fi
}

# Start/enable or stop/disable zapret2 to match the active path.
sync_zapret() {
	z_mode=$1
	ensure_zapret_lastresort
	if [ -x /etc/vpnsplit/zapret-lastresort.sh ]; then
		/etc/vpnsplit/zapret-lastresort.sh "$z_mode" >/dev/null 2>&1 || true
		return 0
	fi
	Z_INIT=/etc/init.d/zapret2
	[ -x "$Z_INIT" ] || return 0
	if [ "$z_mode" = "wan" ]; then
		modprobe nfnetlink_queue 2>/dev/null || true
		modprobe nft_queue 2>/dev/null || true
		"$Z_INIT" enable >/dev/null 2>&1 || true
		if ! pidof nfqws2 >/dev/null 2>&1; then
			"$Z_INIT" start >/dev/null 2>&1 || "$Z_INIT" restart >/dev/null 2>&1 || true
		fi
	else
		if pidof nfqws2 >/dev/null 2>&1; then
			"$Z_INIT" stop >/dev/null 2>&1 || true
		fi
		"$Z_INIT" disable >/dev/null 2>&1 || true
	fi
}

is_zapret_installed() {
	[ -x /etc/init.d/zapret2 ] || [ -x /opt/zapret2/init.d/openwrt/zapret2 ] || [ -x /opt/zapret2/nfq2/nfqws2 ]
}

# Atomically create a router script or config only when it does not already exist.
# Never overwrites or renames an existing file.
CUSTOM_SCRIPTS_FILE="/tmp/pilot-custom-scripts"

_pilot_md5() {
	if command -v md5sum >/dev/null 2>&1; then
		md5sum | awk '{print $1}'
	elif command -v md5 >/dev/null 2>&1; then
		md5 -q
	else
		openssl md5 -r | awk '{print $1}'
	fi
}

_pilot_norm_stream() {
	case "$2" in
		tunnel_routes)
			sed -e "s/^PRIMARY_EP=.*/PRIMARY_EP=''/" -e "s/^BACKUP_EP=.*/BACKUP_EP=''/" "$1"
			;;
		bypass)
			sed -e 's/^BYPASS_IPS=.*/BYPASS_IPS=""/' "$1"
			;;
		*)
			cat "$1"
			;;
	esac
}

record_custom_script() {
	_rcs_p=$1
	[ -n "$_rcs_p" ] || return 0
	if [ -f "$CUSTOM_SCRIPTS_FILE" ] && grep -qxF "$_rcs_p" "$CUSTOM_SCRIPTS_FILE" 2>/dev/null; then
		return 0
	fi
	_rcs_um=$(umask)
	umask 077
	printf '%s\n' "$_rcs_p" >> "$CUSTOM_SCRIPTS_FILE"
	chmod 600 "$CUSTOM_SCRIPTS_FILE" 2>/dev/null || true
	umask "$_rcs_um"
}

clear_custom_script() {
	_ccs_p=$1
	[ -f "$CUSTOM_SCRIPTS_FILE" ] || return 0
	grep -vxF "$_ccs_p" "$CUSTOM_SCRIPTS_FILE" > "${CUSTOM_SCRIPTS_FILE}.tmp.$$" 2>/dev/null || true
	if [ -s "${CUSTOM_SCRIPTS_FILE}.tmp.$$" ]; then
		mv -f "${CUSTOM_SCRIPTS_FILE}.tmp.$$" "$CUSTOM_SCRIPTS_FILE"
	else
		rm -f "${CUSTOM_SCRIPTS_FILE}.tmp.$$" "$CUSTOM_SCRIPTS_FILE"
	fi
}

current_custom_scripts() {
	[ -f "$CUSTOM_SCRIPTS_FILE" ] || return 0
	_cs_out=""
	while IFS= read -r _cs_line; do
		[ -n "$_cs_line" ] && [ -e "$_cs_line" ] || continue
		_cs_out="${_cs_out:+$_cs_out,}$_cs_line"
	done < "$CUSTOM_SCRIPTS_FILE"
	printf '%s' "$_cs_out"
}

current_custom_scripts_sig() {
	[ -f "$CUSTOM_SCRIPTS_FILE" ] || return 0
	_css_items=""
	while IFS= read -r _css_line; do
		[ -n "$_css_line" ] && [ -e "$_css_line" ] || continue
		_css_items="${_css_items}${_css_items:+
}$_css_line"
	done < "$CUSTOM_SCRIPTS_FILE"
	[ -n "$_css_items" ] || return 0
	{
		printf '%s\n' "$_css_items" | sort | while IFS= read -r _css_p; do
			[ -e "$_css_p" ] || continue
			_css_h=$(_pilot_md5 < "$_css_p" 2>/dev/null || echo "-")
			printf '%s:%s\n' "$_css_p" "$_css_h"
		done
	} | _pilot_md5
}

# Extract a top-level shell variable value regardless of double, single, or missing quotes.
_pilot_extract_var() {
	[ -f "$1" ] || return 0
	awk -v name="$2" '
		{
			line = $0
			sub(/\r$/, "", line)
			if (line ~ "^[ \t]*" name "=") {
				sub("^[ \t]*" name "=", "", line)
				if (substr(line, 1, 1) == "\"") {
					line = substr(line, 2)
					sub(/".*/, "", line)
				} else if (substr(line, 1, 1) == "\047") {
					line = substr(line, 2)
					sub(/\047.*/, "", line)
				} else {
					sub(/[ \t]*#.*/, "", line)
				}
				gsub(/^[ \t]+|[ \t]+$/, "", line)
				print line
				exit
			}
		}
	' "$1" 2>/dev/null
}

# Parse BYPASS_IPS from any quote style, validate each token as IPv4, and deduplicate.
_pilot_extract_bypass_ips() {
	_peb_raw=$(_pilot_extract_var "$1" BYPASS_IPS)
	[ -n "$_peb_raw" ] || return 0
	_peb_noglob=0
	case "$-" in *f*) _peb_noglob=1 ;; esac
	set -f
	_peb_out=""
	for _peb_ip in $_peb_raw; do
		valid_ipv4 "$_peb_ip" || continue
		case " $_peb_out " in
			*" $_peb_ip "*) continue ;;
		esac
		_peb_out="${_peb_out:+$_peb_out }$_peb_ip"
	done
	[ "$_peb_noglob" = 0 ] && set +f
	printf '%s' "$_peb_out"
}

_vpn_uci_endpoint() {
	_vue_if=$1
	[ -n "$_vue_if" ] || return 0
	_vue_ep=""
	for _vue_k in \
		"network.${_vue_if}_peer.endpoint_host" \
		"network.@amneziawg_${_vue_if}[0].endpoint_host" \
		"network.@wireguard_${_vue_if}[0].endpoint_host" \
		"network.${_vue_if}.server"; do
		_vue_ep=$(uci -q get "$_vue_k" 2>/dev/null | awk '{ gsub(/[\047"\r]/, ""); print $1; exit }')
		[ -n "$_vue_ep" ] && { printf '%s' "$_vue_ep"; return 0; }
	done
}

# Resolve PRIMARY_EP and BACKUP_EP from UCI first, falling back to old tunnel-routes.sh.
_pilot_resolve_eps() {
	_pre_file=$1
	_ep_p=$(_vpn_uci_endpoint awg0)
	_ep_b=$(_vpn_uci_endpoint awg1)
	if [ -z "$_ep_p" ] || [ -z "$_ep_b" ]; then
		for _pre_v in $(list_vpns 2>/dev/null); do
			case "$_pre_v" in awg0|awg1) continue ;; esac
			_pre_ep=$(_vpn_uci_endpoint "$_pre_v")
			[ -n "$_pre_ep" ] || continue
			if [ -z "$_ep_p" ]; then
				_ep_p=$_pre_ep
			elif [ -z "$_ep_b" ] && [ "$_pre_ep" != "$_ep_p" ]; then
				_ep_b=$_pre_ep
			fi
		done
	fi
	if [ -z "$_ep_p" ] && [ -f "$_pre_file" ]; then
		_ep_p=$(_pilot_extract_var "$_pre_file" PRIMARY_EP | awk '{ gsub(/[\047"]/, ""); print; exit }')
	fi
	if [ -z "$_ep_b" ] && [ -f "$_pre_file" ]; then
		_ep_b=$(_pilot_extract_var "$_pre_file" BACKUP_EP | awk '{ gsub(/[\047"]/, ""); print; exit }')
	fi
}

write_if_missing() {
	_wim_dest=$1
	_wim_mode=$2
	[ -e "$_wim_dest" ] && return 0
	_wim_dir=${_wim_dest%/*}
	mkdir -p "$_wim_dir" || return 1
	_wim_tmp="${_wim_dest}.tmp.$$"
	cat > "$_wim_tmp" || { rm -f "$_wim_tmp"; return 1; }
	chmod "$_wim_mode" "$_wim_tmp" || { rm -f "$_wim_tmp"; return 1; }
	mv -f "$_wim_tmp" "$_wim_dest" || { rm -f "$_wim_tmp"; return 1; }
}

# Deploy when missing, or atomically upgrade an unmodified older shipped script
# whose normalized MD5 matches a released hash; never overwrite user-edited or foreign files
# unless _PILOT_UPGRADE_CUSTOM=1 (explicit user-initiated Safe Apply upgrade).
write_versioned_script() {
	_wvs_dest=$1
	_wvs_mode=$2
	_wvs_ver=$3
	_wvs_norm=$4
	_wvs_known=$5
	_wvs_dir=${_wvs_dest%/*}
	mkdir -p "$_wvs_dir" || return 1
	_wvs_tmp="${_wvs_dest}.tmp.$$"
	cat > "$_wvs_tmp" || { rm -f "$_wvs_tmp"; return 1; }
	if [ ! -e "$_wvs_dest" ]; then
		if [ "${_PILOT_UPGRADE_CUSTOM:-0}" = 1 ]; then
			rm -f "$_wvs_tmp"
			return 0
		fi
		clear_custom_script "$_wvs_dest"
		chmod "$_wvs_mode" "$_wvs_tmp" || { rm -f "$_wvs_tmp"; return 1; }
		mv -f "$_wvs_tmp" "$_wvs_dest" || { rm -f "$_wvs_tmp"; return 1; }
		return 0
	fi
	_wvs_cur_ver=$(sed -n 's/^# pilot-script-ver:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$_wvs_dest" | head -n 1)
	[ -n "$_wvs_cur_ver" ] || _wvs_cur_ver=0
	_wvs_new_hash=$(_pilot_norm_stream "$_wvs_tmp" "$_wvs_norm" | _pilot_md5)
	_wvs_cur_hash=$(_pilot_norm_stream "$_wvs_dest" "$_wvs_norm" | _pilot_md5)
	_wvs_in_custom=0
	if [ -f "$CUSTOM_SCRIPTS_FILE" ] && grep -qxF "$_wvs_dest" "$CUSTOM_SCRIPTS_FILE" 2>/dev/null; then
		_wvs_in_custom=1
	fi
	if [ -n "$_wvs_cur_hash" ] && [ "$_wvs_cur_hash" = "$_wvs_new_hash" ]; then
		if [ "${_PILOT_UPGRADE_CUSTOM:-0}" != 1 ] || [ "$_wvs_in_custom" != 1 ]; then
			clear_custom_script "$_wvs_dest"
			rm -f "$_wvs_tmp"
			return 0
		fi
	fi
	_wvs_matched=0
	case " $_wvs_known " in
		*" $_wvs_cur_hash "*) _wvs_matched=1 ;;
	esac
	if [ "${_PILOT_UPGRADE_CUSTOM:-0}" = 1 ] || { [ "$_wvs_matched" = 1 ] && [ "$_wvs_cur_ver" -le "$_wvs_ver" ] 2>/dev/null; }; then
		case "$_wvs_norm" in
			tunnel_routes)
				_ep_p=""; _ep_b=""
				_pilot_resolve_eps "$_wvs_dest"
				if [ -n "$_ep_p" ] || [ -n "$_ep_b" ]; then
					_P_VAL=$_ep_p _B_VAL=$_ep_b awk '
						BEGIN { q = sprintf("%c", 39) }
						/^PRIMARY_EP=/ { print "PRIMARY_EP=" q ENVIRON["_P_VAL"] q; next }
						/^BACKUP_EP=/ { print "BACKUP_EP=" q ENVIRON["_B_VAL"] q; next }
						{ print }
					' "$_wvs_tmp" > "${_wvs_tmp}.sub" && mv -f "${_wvs_tmp}.sub" "$_wvs_tmp" || { rm -f "$_wvs_tmp" "${_wvs_tmp}.sub"; return 1; }
				fi
				;;
			bypass)
				_by_val=$(_pilot_extract_bypass_ips "$_wvs_dest")
				if [ -n "$_by_val" ]; then
					_BY_VAL=$_by_val awk '
						/^BYPASS_IPS=/ { print "BYPASS_IPS=\"" ENVIRON["_BY_VAL"] "\""; next }
						{ print }
					' "$_wvs_tmp" > "${_wvs_tmp}.sub" && mv -f "${_wvs_tmp}.sub" "$_wvs_tmp" || { rm -f "$_wvs_tmp" "${_wvs_tmp}.sub"; return 1; }
				fi
				;;
		esac
		if [ "${_PILOT_UPGRADE_CUSTOM:-0}" = 1 ]; then
			sh -n "$_wvs_tmp" >/dev/null 2>&1 || { rm -f "$_wvs_tmp"; return 1; }
			cp -p "$_wvs_dest" "${_wvs_dest}.pre-pilot" || { rm -f "$_wvs_tmp"; return 1; }
			_PILOT_UPGRADED_LIST="${_PILOT_UPGRADED_LIST:+$_PILOT_UPGRADED_LIST }$_wvs_dest"
			if [ -d "$SAFE_DIR" ] && [ -f "$SAFE_DIR/side.scripts.flag" ]; then
				printf '%s\n' "$_wvs_dest" >> "$SAFE_DIR/side.scripts.upgraded"
				chmod 600 "$SAFE_DIR/side.scripts.upgraded" 2>/dev/null || true
			fi
		fi
		chmod "$_wvs_mode" "$_wvs_tmp" || { rm -f "$_wvs_tmp"; return 1; }
		mv -f "$_wvs_tmp" "$_wvs_dest" || { rm -f "$_wvs_tmp"; return 1; }
		clear_custom_script "$_wvs_dest"
		return 0
	fi
	rm -f "$_wvs_tmp"
	record_custom_script "$_wvs_dest"
	logger -t pilot "custom script kept: $_wvs_dest" 2>/dev/null || true
	return 0
}

# Record RouterPilot paths in /etc/sysupgrade.conf so a firmware upgrade that
# keeps settings retains /etc/vpnsplit/ and the app's hotplug/init scripts
# (including 30-pc-bypass, which holds BYPASS_IPS). Comments, blanks, and
# every other line stay. A managed line is added when that path exists and
# removed when the app has deleted it. A missing file is created. Staging runs
# in /tmp (RAM) so an unchanged file causes zero flash writes.
sync_sysupgrade_conf() {
	_ss_conf=/etc/sysupgrade.conf
	_ss_want="/tmp/pilot-sysupgrade.want.$$"
	_ss_stage="/tmp/pilot-sysupgrade.stage.$$"
	_ss_flash="${_ss_conf}.tmp.$$"
	_ss_um=$(umask)
	umask 022
	: > "$_ss_want" || { rm -f "$_ss_want"; umask "$_ss_um"; return 1; }
	if [ -d /etc/vpnsplit ]; then
		printf '%s\n' /etc/vpnsplit/ >> "$_ss_want" || { rm -f "$_ss_want"; umask "$_ss_um"; return 1; }
	fi
	for _ss_f in \
		/etc/hotplug.d/iface/30-pc-bypass \
		/etc/hotplug.d/iface/31-vpnsplit \
		/etc/hotplug.d/iface/40-vpnsplit-routes \
		/etc/hotplug.d/iface/41-awg-restart \
		/etc/hotplug.d/net/99-vpnsplit-routes \
		/etc/hotplug.d/dhcp/40-pilot-vendor \
		/etc/init.d/vpnfailover \
		/etc/init.d/pilot-leds
	do
		if [ -e "$_ss_f" ]; then
			printf '%s\n' "$_ss_f" >> "$_ss_want" || { rm -f "$_ss_want"; umask "$_ss_um"; return 1; }
		fi
	done
	if [ ! -f "$_ss_conf" ]; then
		if [ ! -s "$_ss_want" ]; then
			rm -f "$_ss_want"
			umask "$_ss_um"
			return 0
		fi
		{
			printf '%s\n' "# RouterPilot paths preserved across sysupgrade"
			cat "$_ss_want"
		} > "$_ss_stage" || { rm -f "$_ss_stage" "$_ss_want"; umask "$_ss_um"; return 1; }
		rm -f "$_ss_want"
		cp "$_ss_stage" "$_ss_flash" || { rm -f "$_ss_stage" "$_ss_flash"; umask "$_ss_um"; return 1; }
		rm -f "$_ss_stage"
		chmod 644 "$_ss_flash" || { rm -f "$_ss_flash"; umask "$_ss_um"; return 1; }
		mv -f "$_ss_flash" "$_ss_conf" || { rm -f "$_ss_flash"; umask "$_ss_um"; return 1; }
		umask "$_ss_um"
		return 0
	fi
	awk -v wantfile="$_ss_want" '
	function trim(s) {
		sub(/\r$/, "", s)
		gsub(/^[ \t]+|[ \t]+$/, "", s)
		return s
	}
	function canon(s) {
		if (s == "/etc/vpnsplit") return "/etc/vpnsplit/"
		sub(/\/$/, "", s)
		if (s == "/etc/vpnsplit") return "/etc/vpnsplit/"
		return s
	}
	BEGIN {
		owned["/etc/vpnsplit/"] = 1
		owned["/etc/hotplug.d/iface/30-pc-bypass"] = 1
		owned["/etc/hotplug.d/iface/31-vpnsplit"] = 1
		owned["/etc/hotplug.d/iface/40-vpnsplit-routes"] = 1
		owned["/etc/hotplug.d/iface/41-awg-restart"] = 1
		owned["/etc/hotplug.d/net/99-vpnsplit-routes"] = 1
		owned["/etc/hotplug.d/dhcp/40-pilot-vendor"] = 1
		owned["/etc/init.d/vpnfailover"] = 1
		owned["/etc/init.d/pilot-leds"] = 1
		order[1] = "/etc/vpnsplit/"
		order[2] = "/etc/hotplug.d/iface/30-pc-bypass"
		order[3] = "/etc/hotplug.d/iface/31-vpnsplit"
		order[4] = "/etc/hotplug.d/iface/40-vpnsplit-routes"
		order[5] = "/etc/hotplug.d/iface/41-awg-restart"
		order[6] = "/etc/hotplug.d/net/99-vpnsplit-routes"
		order[7] = "/etc/hotplug.d/dhcp/40-pilot-vendor"
		order[8] = "/etc/init.d/vpnfailover"
		order[9] = "/etc/init.d/pilot-leds"
		order_n = 9
		while ((getline w < wantfile) > 0) {
			w = trim(w)
			if (w != "") wanted[w] = 1
		}
		close(wantfile)
	}
	{
		t = trim($0)
		if (t == "" || substr(t, 1, 1) == "#") { print $0; next }
		c = canon(t)
		if (c in owned) {
			if ((c in wanted) && !(c in seen)) {
				print c
				seen[c] = 1
			}
			next
		}
		print $0
	}
	END {
		for (i = 1; i <= order_n; i++) {
			p = order[i]
			if ((p in wanted) && !(p in seen)) print p
		}
	}
	' "$_ss_conf" > "$_ss_stage" || { rm -f "$_ss_stage" "$_ss_want"; umask "$_ss_um"; return 1; }
	rm -f "$_ss_want"
	if cmp -s "$_ss_stage" "$_ss_conf" 2>/dev/null; then
		rm -f "$_ss_stage"
		umask "$_ss_um"
		return 0
	fi
	# Preserve the existing mode with POSIX `cp -p` (BusyBox and macOS).
	cp -p "$_ss_conf" "$_ss_flash" || { rm -f "$_ss_stage" "$_ss_flash"; umask "$_ss_um"; return 1; }
	cat "$_ss_stage" > "$_ss_flash" || { rm -f "$_ss_stage" "$_ss_flash"; umask "$_ss_um"; return 1; }
	rm -f "$_ss_stage"
	mv -f "$_ss_flash" "$_ss_conf" || { rm -f "$_ss_flash"; umask "$_ss_um"; return 1; }
	umask "$_ss_um"
	return 0
}

ensure_route_sh() {
	write_versioned_script /etc/vpnsplit/route.sh 755 2 none "25aa7037e1b0ae6a6e2ec0fbe0388060 ce56380a149b2099640e251f063433ff 5e08ac1f2e45cf008a2331686f737654" << 'EOF'
#!/bin/sh
# pilot-script-ver: 2
# Ensure direct-marked traffic (fwmark 0x200) goes via WAN (table 200)
# and VPN-marked traffic (fwmark 0x100) goes via active VPN (table 100).
valid_if() {
	case "$1" in ""|-*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
	[ "${#1}" -le 15 ]
}
valid_v4() {
	case "$1" in ""|*[!0-9.]*|*..*|.*|*.) return 1 ;; esac
	case "$1" in *.*.*.*.*) return 1 ;; *.*.*.*) ;; *) return 1 ;; esac
	_o1=${1%%.*}; _r1=${1#*.}
	_o2=${_r1%%.*}; _r2=${_r1#*.}
	_o3=${_r2%%.*}; _o4=${_r2#*.}
	case "$_o4" in *.*) return 1 ;; esac
	for _o in "$_o1" "$_o2" "$_o3" "$_o4"; do
		case "$_o" in ""|*[!0-9]*) return 1 ;; esac
		[ "${#_o}" -le 3 ] || return 1
		[ "$_o" -le 255 ] 2>/dev/null || return 1
	done
	return 0
}
wan_if() {
	_noglob=0
	case "$-" in *f*) _noglob=1 ;; esac
	set -f
	_i=0
	while _zname=$(uci -q get "firewall.@zone[$_i].name" 2>/dev/null) && [ -n "$_zname" ] && [ "$_i" -lt 32 ]; do
		if [ "$_zname" = "wan" ]; then
			for _n in $(uci -q get "firewall.@zone[$_i].network" 2>/dev/null); do
				if valid_if "$_n"; then
					[ "$_noglob" = 0 ] && set +f
					echo "$_n"
					return 0
				fi
			done
		fi
		_i=$((_i + 1))
	done
	_sifs=$IFS
	IFS='
'
	for _line in $(uci -q show network 2>/dev/null); do
		case "$_line" in
			network.*.proto=*)
				_nm=${_line#network.}; _nm=${_nm%%.proto=*}
				_pr=${_line#*=}; _pr=${_pr#\'}; _pr=${_pr%\'}
				case "$_nm" in lan|loopback|wan6) continue ;; esac
				case "$_pr" in
					dhcp|pppoe|static|ncm|qmi|mbim)
						if valid_if "$_nm"; then
							[ "$_noglob" = 0 ] && set +f
							IFS=$_sifs
							echo "$_nm"
							return 0
						fi
						;;
				esac
				;;
		esac
	done
	[ "$_noglob" = 0 ] && set +f
	IFS=$_sifs
}

valid_gw() {
	valid_v4 "$1" || return 1
	[ "$1" != "0.0.0.0" ]
}
collect_vpn_devs() {
	_cv_noglob=0
	case "$-" in *f*) _cv_noglob=1 ;; esac
	set -f
	_cv=$(uci -q show network 2>/dev/null | sed "s/'//g" | awk -F'[.=]' '
		$3=="proto" && ($4=="amneziawg" || $4=="wireguard" || $4=="openvpn" || $4=="wg" || $4=="tun" || $4=="pptp" || $4=="l2tp" || $4=="xray") { printf "%s ", $2 }
	')
	for _cv_n in $_cv; do
		_cv_d=$(uci -q get "network.${_cv_n}.device" 2>/dev/null)
		_cv_d=${_cv_d#\'}; _cv_d=${_cv_d%\'}
		[ -n "$_cv_d" ] && _cv="$_cv $_cv_d"
		_cv_p=$(uci -q get "network.${_cv_n}.proto" 2>/dev/null)
		_cv_p=${_cv_p#\'}; _cv_p=${_cv_p%\'}
		case "$_cv_p" in
			pptp|l2tp) _cv="$_cv ${_cv_p}-${_cv_n}" ;;
		esac
	done
	set +f
	for _cv_k in /sys/class/net/wg* /sys/class/net/awg* /sys/class/net/tun* /sys/class/net/tap*; do
		[ -e "$_cv_k" ] || continue
		_cv="$_cv ${_cv_k##*/}"
	done
	if [ "$_cv_noglob" = 1 ]; then set -f; else set +f; fi
	printf '%s' "$_cv"
}
pick_wan_route() {
	awk -v tuns=" $1 " '
		function is_vpn(dv,    n, i, a) {
			if (dv == "") return 1
			if (dv ~ /^(wg|awg|tun|tap)/) return 1
			if (dv ~ /^(pptp|l2tp)-/) return 1
			n = split(tuns, a, " ")
			for (i = 1; i <= n; i++) if (a[i] != "" && a[i] == dv) return 1
			return 0
		}
		$1 == "default" || $1 == "0.0.0.0/0" {
			gw = ""; dv = ""
			for (i = 1; i <= NF; i++) {
				if ($i == "via" && i < NF) gw = $(i+1)
				if ($i == "dev" && i < NF) dv = $(i+1)
			}
			if (is_vpn(dv)) next
			if (gw != "" && gw != "0.0.0.0" && gw ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print dv "|" gw; exit }
			if (dv ~ /^pppoe-/ || dv ~ /^ppp[0-9]/) { print dv "|"; exit }
		}
	'
}
resolve_wan_pair() {
	_ap_dev=""
	_ap_gw=""
	_ap_ppp=0
	if valid_if "$WAN_DEV" && valid_gw "$WAN_GW"; then
		_ap_dev=$WAN_DEV
		_ap_gw=$WAN_GW
	elif valid_if "$WAN_DEV"; then
		case "$WAN_PROTO" in
			pppoe|pptp|l2tp|pppoa|ppp) _ap_dev=$WAN_DEV; _ap_ppp=1 ;;
		esac
		if [ -z "$_ap_dev" ]; then
			case "$WAN_DEV" in
				pppoe-*|ppp[0-9]*) _ap_dev=$WAN_DEV; _ap_ppp=1 ;;
			esac
		fi
	fi
	if [ -z "$_ap_dev" ]; then
		_ap_excl=$(collect_vpn_devs)
		_ap_ml=$( (ip -4 route show 0.0.0.0/0 table main 2>/dev/null; ip route show table main 2>/dev/null) | pick_wan_route "$_ap_excl")
		if [ -z "$_ap_ml" ]; then
			_ap_ml=$(ip route show table 200 2>/dev/null | pick_wan_route "$_ap_excl")
		fi
		if [ -n "$_ap_ml" ]; then
			_ap_dev=${_ap_ml%%|*}
			_ap_gw=${_ap_ml#*|}
			if ! valid_gw "$_ap_gw"; then
				_ap_gw=""
				_ap_ppp=1
			fi
		fi
	fi
	printf '%s|%s|%s\n' "$_ap_dev" "$_ap_gw" "$_ap_ppp"
}

WAN_IF=$(wan_if 2>/dev/null)
WAN_DEV=""
WAN_GW=""
WAN_PROTO=""
if [ -n "$WAN_IF" ]; then
	WAN_PROTO=$(uci -q get "network.${WAN_IF}.proto" 2>/dev/null | tr -d "'")
	_st=""
	if command -v ubus >/dev/null 2>&1; then
		_st=$(ubus call "network.interface.$WAN_IF" status 2>/dev/null)
	fi
	[ -z "$_st" ] && _st=$(ifstatus "$WAN_IF" 2>/dev/null)
	if [ -n "$_st" ]; then
		_flat=$(printf '%s\n' "$_st" | tr ',{}[]' '\n\n\n\n\n')
		WAN_DEV=$(printf '%s\n' "$_flat" | awk '
			/"l3_device"[[:space:]]*:/ { s=$0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3=s }
			/"device"[[:space:]]*:/ { s=$0; sub(/.*"device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); dv=s }
			END { print (l3 != "" ? l3 : dv) }
		')
		WAN_GW=$(printf '%s\n' "$_flat" | awk '/"nexthop"[[:space:]]*:/ { s=$0; sub(/.*"nexthop"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); if (s != "" && s != "0.0.0.0") { print s; exit } }')
	fi
fi
_pair=$(resolve_wan_pair)
WAN_DEV=${_pair%%|*}
_prest=${_pair#*|}
WAN_GW=${_prest%%|*}
_wan_ppp=${_prest#*|}
if [ "$_wan_ppp" = 1 ] && valid_if "$WAN_DEV"; then
	ip route replace table 200 default dev "$WAN_DEV" 2>/dev/null || exit 1
elif valid_if "$WAN_DEV" && valid_gw "$WAN_GW"; then
	ip route replace table 200 default via "$WAN_GW" dev "$WAN_DEV" 2>/dev/null || exit 1
fi
_n=0; while ip rule del fwmark 0x200 table 200 2>/dev/null; do _n=$((_n + 1)); [ "$_n" -gt 20 ] && break; done
ip rule add fwmark 0x200 table 200 priority 90 2>/dev/null || exit 1
_n=0; while ip rule del fwmark 0x100 table 100 2>/dev/null; do _n=$((_n + 1)); [ "$_n" -gt 20 ] && break; done
ip rule add fwmark 0x100 table 100 priority 110 2>/dev/null || exit 1
RU_DNS=""
[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf
_n=0; while ip rule del priority 95 2>/dev/null; do _n=$((_n + 1)); [ "$_n" -gt 50 ] && break; done
for _ns in $RU_DNS; do
	valid_v4 "$_ns" && ip rule add to "$_ns" table 200 priority 95 2>/dev/null || true
done
exit 0
EOF
}

ensure_tunnel_routes_sh() {
	write_versioned_script /etc/vpnsplit/tunnel-routes.sh 755 2 tunnel_routes "f526c1e30a7e6fdf4173a51de1595e69 7bee04ccb5d64eeb78bfef88e8f56700 48e75bca8beb8f3e19610225c8dd72dd c7b6588db89d7a1370e3602ad1992b01" << 'EOF'
#!/bin/sh
# pilot-script-ver: 2
# Install routes for split or full VPN routing using dynamic WAN and VPN discovery.
PRIMARY_EP=''
BACKUP_EP=''
HANDSHAKE_MAX=180
STATE_FILE=/tmp/vpnsplit.active

valid_if() {
	case "$1" in ""|-*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
	[ "${#1}" -le 15 ]
}
valid_v4() {
	case "$1" in ""|*[!0-9.]*|*..*|.*|*.) return 1 ;; esac
	case "$1" in *.*.*.*.*) return 1 ;; *.*.*.*) ;; *) return 1 ;; esac
	_o1=${1%%.*}; _r1=${1#*.}
	_o2=${_r1%%.*}; _r2=${_r1#*.}
	_o3=${_r2%%.*}; _o4=${_r2#*.}
	case "$_o4" in *.*) return 1 ;; esac
	for _o in "$_o1" "$_o2" "$_o3" "$_o4"; do
		case "$_o" in ""|*[!0-9]*) return 1 ;; esac
		[ "${#_o}" -le 3 ] || return 1
		[ "$_o" -le 255 ] 2>/dev/null || return 1
	done
	return 0
}
wan_if() {
	_noglob=0
	case "$-" in *f*) _noglob=1 ;; esac
	set -f
	_i=0
	while _zname=$(uci -q get "firewall.@zone[$_i].name" 2>/dev/null) && [ -n "$_zname" ] && [ "$_i" -lt 32 ]; do
		if [ "$_zname" = "wan" ]; then
			for _n in $(uci -q get "firewall.@zone[$_i].network" 2>/dev/null); do
				if valid_if "$_n"; then
					[ "$_noglob" = 0 ] && set +f
					echo "$_n"
					return 0
				fi
			done
		fi
		_i=$((_i + 1))
	done
	_sifs=$IFS
	IFS='
'
	for _line in $(uci -q show network 2>/dev/null); do
		case "$_line" in
			network.*.proto=*)
				_nm=${_line#network.}; _nm=${_nm%%.proto=*}
				_pr=${_line#*=}; _pr=${_pr#\'}; _pr=${_pr%\'}
				case "$_nm" in lan|loopback|wan6) continue ;; esac
				case "$_pr" in
					dhcp|pppoe|static|ncm|qmi|mbim)
						if valid_if "$_nm"; then
							[ "$_noglob" = 0 ] && set +f
							IFS=$_sifs
							echo "$_nm"
							return 0
						fi
						;;
				esac
				;;
		esac
	done
	[ "$_noglob" = 0 ] && set +f
	IFS=$_sifs
}
discover_vpns() {
	_out=""
	_add_v() {
		valid_if "$1" || return 0
		case "$1" in wan|wan6|lan|lan[0-9]*|br-*|pppoe-*|ifb*|teql*|erspan*|gretap*|ip6gre*|veth*|docker*|lo|direct|eth*|wlan*|phy*|sit*|gre*|ip6tnl*|bonding_masters|dummy*) return 0 ;; esac
		case " $_out " in *" $1 "*) ;; *) _out="${_out:+$_out }$1" ;; esac
	}
	_sifs=$IFS
	IFS='
'
	for _c in $(uci -q show network 2>/dev/null | awk -F'[.=]' '
		$2 == "loopback" || $2 == "lan" || $2 == "" { next }
		$2 ~ /_peer$/ { b=substr($2, 1, length($2)-5); if (b != "") peers[b]=1; next }
		$3 == "" && $4 ~ /^'\''?interface'\''?$/ { ifx[$2]=1; next }
		$3 == "proto" && $4 ~ /^'\''?(amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray)'\''?$/ { found[$2]=1; ifx[$2]=1; next }
		$3 == "private_key" { found[$2]=1; ifx[$2]=1; next }
		END { for (b in peers) if (b in ifx) found[b]=1; for (k in found) print k }
	'); do
		_add_v "$_c"
	done
	IFS=$_sifs
	for _p in /sys/class/net/*; do
		[ -e "$_p" ] || continue
		_c=${_p##*/}
		case " $_out " in *" $_c "*) continue ;; esac
		if awg show "$_c" >/dev/null 2>&1 || wg show "$_c" >/dev/null 2>&1 || [ -e "/sys/class/net/$_c/tun_flags" ]; then
			_add_v "$_c"
		fi
	done
	echo "$_out"
}
vpn_dev() {
	_vd=$1
	[ -d "/sys/class/net/$_vd" ] && { echo "$_vd"; return 0; }
	_vd_pr=$(uci -q get "network.${_vd}.proto" 2>/dev/null)
	case "$_vd_pr" in
		pptp|l2tp)
			_vd_st=""
			if command -v ubus >/dev/null 2>&1; then
				_vd_st=$(ubus call "network.interface.$_vd" status 2>/dev/null)
			fi
			[ -z "$_vd_st" ] && command -v ifstatus >/dev/null 2>&1 && _vd_st=$(ifstatus "$_vd" 2>/dev/null)
			if [ -n "$_vd_st" ]; then
				_vd_l3=$(printf '%s\n' "$_vd_st" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk '
					/"up"[[:space:]]*:[[:space:]]*true/ { up=1 }
					/"l3_device"[[:space:]]*:/ { if (l3=="") { s=$0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3=s } }
					END { if (up==1 && l3!="") print l3 }
				')
				if [ -n "$_vd_l3" ] && [ -d "/sys/class/net/$_vd_l3" ]; then
					echo "$_vd_l3"
					return 0
				fi
			fi
			[ -d "/sys/class/net/${_vd_pr}-${_vd}" ] && { echo "${_vd_pr}-${_vd}"; return 0; }
			;;
	esac
	_vd_cfg=$(uci -q get "network.${_vd}.device" 2>/dev/null)
	[ -n "$_vd_cfg" ] && [ -d "/sys/class/net/$_vd_cfg" ] && { echo "$_vd_cfg"; return 0; }
	return 1
}
iface_runtime_dns() {
	_ird_if=$1
	_ird_json=""
	if command -v ubus >/dev/null 2>&1; then
		_ird_json=$(ubus call "network.interface.$_ird_if" status 2>/dev/null)
	fi
	[ -z "$_ird_json" ] && command -v ifstatus >/dev/null 2>&1 && _ird_json=$(ifstatus "$_ird_if" 2>/dev/null)
	[ -n "$_ird_json" ] || return 0
	printf '%s\n' "$_ird_json" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk '
		BEGIN { in_inact=0; depth=0; in_dns=0; out="" }
		{
			line=$0
			ob=gsub(/\{/, "{", line); cb=gsub(/\}/, "}", line)
			if (!in_inact && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) { in_inact=1; idp=depth+ob-cb }
			if (!in_inact) {
				if ($0 ~ /"dns-server"[[:space:]]*:[[:space:]]*\[/) in_dns=1
				else if (in_dns) {
					if ($0 ~ /\]/) in_dns=0
					else if ($0 ~ /"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/) {
						s=$0; sub(/[^"]*"/, "", s); sub(/".*/, "", s)
						out = (out == "" ? s : out " " s)
					}
				}
			}
			depth += ob - cb
			if (in_inact && depth < idp) in_inact=0
		}
		END { print out }
	'
}
alive() {
	_dev=$(vpn_dev "$1" 2>/dev/null) || return 1
	[ -d "/sys/class/net/$_dev" ] || return 1
	_pr=$(uci -q get "network.$1.proto" 2>/dev/null)
	case "$_pr" in
		openvpn|tun|pptp|l2tp|xray)
			_al_raw="$(uci -q get "network.$1.dns" 2>/dev/null) $(uci -q get "network.$1_peer.dns" 2>/dev/null)"
			if [ -f "/etc/vpnsplit/secrets/$1.conf" ]; then
				_al_raw="$_al_raw $(sed -n 's/^[[:space:]]*[Dd][Nn][Ss][[:space:]]*=[[:space:]]*//p' "/etc/vpnsplit/secrets/$1.conf" 2>/dev/null)"
			fi
			_al_raw="$_al_raw $(iface_runtime_dns "$1")"
			if [ -f /etc/vpnsplit/dns.conf ]; then
				_al_gl=$(sed -n 's/^[[:space:]]*GLOBAL_DNS[[:space:]]*=[[:space:]]*["'\'']\{0,1\}\([^"'\'']*\)["'\'']\{0,1\}.*/\1/p' /etc/vpnsplit/dns.conf 2>/dev/null | head -1)
				_al_raw="$_al_raw $_al_gl"
			fi
			_al_seen=""
			for _al_ip in $(printf '%s' "$_al_raw" | tr -d "\"'" | tr ',' ' '); do
				_al_ip=${_al_ip%%/*}
				valid_v4 "$_al_ip" || continue
				case "$_al_ip" in 127.*|0.*|169.254.*) continue ;; esac
				case " $_al_seen " in *" $_al_ip "*) continue ;; esac
				_al_seen="${_al_seen:+$_al_seen }$_al_ip"
			done
			[ -n "$_al_seen" ] || _al_seen="208.67.222.222 94.140.14.14"
			for _al_ip in $_al_seen; do
				ping -I "$_dev" -c 1 -W 3 "$_al_ip" >/dev/null 2>&1 && return 0
			done
			return 1
			;;
	esac
	_hs=$(awg show "$_dev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	if [ -z "$_hs" ] || [ "$_hs" -eq 0 ] 2>/dev/null; then
		_hs=$(wg show "$_dev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	fi
	if [ -n "$_hs" ] && [ "$_hs" -gt 0 ] 2>/dev/null; then
		_now=$(date +%s)
		[ $((_now - _hs)) -lt "$HANDSHAKE_MAX" ]
		return $?
	fi
	[ -e "/sys/class/net/$_dev/tun_flags" ] && return 0
	return 1
}

valid_gw() {
	valid_v4 "$1" || return 1
	[ "$1" != "0.0.0.0" ]
}
collect_vpn_devs() {
	_cv_noglob=0
	case "$-" in *f*) _cv_noglob=1 ;; esac
	set -f
	_cv=$(uci -q show network 2>/dev/null | sed "s/'//g" | awk -F'[.=]' '
		$3=="proto" && ($4=="amneziawg" || $4=="wireguard" || $4=="openvpn" || $4=="wg" || $4=="tun" || $4=="pptp" || $4=="l2tp" || $4=="xray") { printf "%s ", $2 }
	')
	for _cv_n in $_cv; do
		_cv_d=$(uci -q get "network.${_cv_n}.device" 2>/dev/null)
		_cv_d=${_cv_d#\'}; _cv_d=${_cv_d%\'}
		[ -n "$_cv_d" ] && _cv="$_cv $_cv_d"
		_cv_p=$(uci -q get "network.${_cv_n}.proto" 2>/dev/null)
		_cv_p=${_cv_p#\'}; _cv_p=${_cv_p%\'}
		case "$_cv_p" in
			pptp|l2tp) _cv="$_cv ${_cv_p}-${_cv_n}" ;;
		esac
	done
	set +f
	for _cv_k in /sys/class/net/wg* /sys/class/net/awg* /sys/class/net/tun* /sys/class/net/tap*; do
		[ -e "$_cv_k" ] || continue
		_cv="$_cv ${_cv_k##*/}"
	done
	if [ "$_cv_noglob" = 1 ]; then set -f; else set +f; fi
	printf '%s' "$_cv"
}
pick_wan_route() {
	awk -v tuns=" $1 " '
		function is_vpn(dv,    n, i, a) {
			if (dv == "") return 1
			if (dv ~ /^(wg|awg|tun|tap)/) return 1
			if (dv ~ /^(pptp|l2tp)-/) return 1
			n = split(tuns, a, " ")
			for (i = 1; i <= n; i++) if (a[i] != "" && a[i] == dv) return 1
			return 0
		}
		$1 == "default" || $1 == "0.0.0.0/0" {
			gw = ""; dv = ""
			for (i = 1; i <= NF; i++) {
				if ($i == "via" && i < NF) gw = $(i+1)
				if ($i == "dev" && i < NF) dv = $(i+1)
			}
			if (is_vpn(dv)) next
			if (gw != "" && gw != "0.0.0.0" && gw ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print dv "|" gw; exit }
			if (dv ~ /^pppoe-/ || dv ~ /^ppp[0-9]/) { print dv "|"; exit }
		}
	'
}
resolve_wan_pair() {
	_ap_dev=""
	_ap_gw=""
	_ap_ppp=0
	if valid_if "$WAN_DEV" && valid_gw "$WAN_GW"; then
		_ap_dev=$WAN_DEV
		_ap_gw=$WAN_GW
	elif valid_if "$WAN_DEV"; then
		case "$WAN_PROTO" in
			pppoe|pptp|l2tp|pppoa|ppp) _ap_dev=$WAN_DEV; _ap_ppp=1 ;;
		esac
		if [ -z "$_ap_dev" ]; then
			case "$WAN_DEV" in
				pppoe-*|ppp[0-9]*) _ap_dev=$WAN_DEV; _ap_ppp=1 ;;
			esac
		fi
	fi
	if [ -z "$_ap_dev" ]; then
		_ap_excl=$(collect_vpn_devs)
		_ap_ml=$( (ip -4 route show 0.0.0.0/0 table main 2>/dev/null; ip route show table main 2>/dev/null) | pick_wan_route "$_ap_excl")
		if [ -z "$_ap_ml" ]; then
			_ap_ml=$(ip route show table 200 2>/dev/null | pick_wan_route "$_ap_excl")
		fi
		if [ -n "$_ap_ml" ]; then
			_ap_dev=${_ap_ml%%|*}
			_ap_gw=${_ap_ml#*|}
			if ! valid_gw "$_ap_gw"; then
				_ap_gw=""
				_ap_ppp=1
			fi
		fi
	fi
	printf '%s|%s|%s\n' "$_ap_dev" "$_ap_gw" "$_ap_ppp"
}

WAN_IF=$(wan_if 2>/dev/null)
WAN_DEV=""
GW=""
WAN_GW=""
WAN_PROTO=""
if [ -n "$WAN_IF" ]; then
	WAN_PROTO=$(uci -q get "network.${WAN_IF}.proto" 2>/dev/null | tr -d "'")
	_st=""
	if command -v ubus >/dev/null 2>&1; then
		_st=$(ubus call "network.interface.$WAN_IF" status 2>/dev/null)
	fi
	[ -z "$_st" ] && _st=$(ifstatus "$WAN_IF" 2>/dev/null)
	if [ -n "$_st" ]; then
		_flat=$(printf '%s\n' "$_st" | tr ',{}[]' '\n\n\n\n\n')
		WAN_DEV=$(printf '%s\n' "$_flat" | awk '
			/"l3_device"[[:space:]]*:/ { s=$0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3=s }
			/"device"[[:space:]]*:/ { s=$0; sub(/.*"device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); dv=s }
			END { print (l3 != "" ? l3 : dv) }
		')
		GW=$(printf '%s\n' "$_flat" | awk '/"nexthop"[[:space:]]*:/ { s=$0; sub(/.*"nexthop"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); if (s != "" && s != "0.0.0.0") { print s; exit } }')
	fi
fi
VPNS=$(discover_vpns)
VPN_DEVS=""
for _v in $VPNS; do
	_vk=$(vpn_dev "$_v" 2>/dev/null || true)
	[ -n "$_vk" ] && VPN_DEVS="$VPN_DEVS $_vk"
done
WAN_GW=$GW
_pair=$(resolve_wan_pair)
WAN_DEV=${_pair%%|*}
_prest=${_pair#*|}
GW=${_prest%%|*}
WAN_GW=$GW
_wan_ppp=${_prest#*|}
if [ "$_wan_ppp" = 1 ]; then
	valid_if "$WAN_DEV" || { echo "wan gateway not found" >&2; exit 1; }
else
	valid_if "$WAN_DEV" && valid_gw "$GW" || { echo "wan gateway not found" >&2; exit 1; }
fi

# Pin every VPN endpoint to WAN so tunnel handshakes never loop into the tunnel.
_eps="$PRIMARY_EP $BACKUP_EP"
for _v in $VPNS; do
	_ep1=$(uci -q get "network.${_v}_peer.endpoint_host" 2>/dev/null)
	_ep2=$(uci -q get "network.${_v}.server" 2>/dev/null)
	_eps="$_eps $_ep1 $_ep2"
done
for _ep in $_eps; do
	if valid_v4 "$_ep"; then
		if [ "$_wan_ppp" = 1 ]; then
			ip route replace "$_ep/32" dev "$WAN_DEV" 2>/dev/null || exit 1
		else
			ip route replace "$_ep/32" via "$GW" dev "$WAN_DEV" 2>/dev/null || exit 1
		fi
	fi
done
if [ "$_wan_ppp" = 1 ]; then
	ip route replace default dev "$WAN_DEV" metric 100 2>/dev/null || exit 1
else
	ip route replace default via "$GW" dev "$WAN_DEV" metric 100 2>/dev/null || exit 1
fi

ACTIVE=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' "$STATE_FILE" 2>/dev/null)
if ! valid_if "$ACTIVE"; then ACTIVE=""; fi
if [ -z "$ACTIVE" ]; then
	_f=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' /etc/vpnsplit/force 2>/dev/null)
	if valid_if "$_f"; then
		ACTIVE=$_f
	else
		for _v in $VPNS; do
			if alive "$_v"; then ACTIVE=$_v; break; fi
		done
		[ -n "$ACTIVE" ] || ACTIVE="direct"
	fi
	echo "$ACTIVE" > "$STATE_FILE" 2>/dev/null || true
fi

_active_alive=0
case "$ACTIVE" in
	""|wan|direct) ;;
	*)
		case " $VPNS " in
			*" $ACTIVE "*) alive "$ACTIVE" && _active_alive=1 ;;
		esac
		;;
esac

_vpn_only_split=0
if [ ! -f /etc/vpnsplit/force ] && [ ! -f /etc/nftables.d/36-pilot-fullvpn.nft ]; then
	_has_direct=0
	_has_vpn=0
	_noglob=0
	case "$-" in *f*) _noglob=1 ;; esac
	set +f
	for _mf in /etc/vpnsplit/prefix-files/*.meta /etc/vpnsplit/name-files/*.meta; do
		[ -f "$_mf" ] || continue
		case "$(sed -n 's/^target=//p' "$_mf" | head -n 1)" in
			direct) _has_direct=1 ;;
			vpn) _has_vpn=1 ;;
		esac
	done
	[ "$_noglob" = 1 ] && set -f
	for _ipf in /etc/vpnsplit/user-direct-ips /etc/vpnsplit/builtin-direct-ips; do
		if [ -f "$_ipf" ] && awk 'NF && $0 !~ /^#/ { found=1; exit } END { exit !found }' "$_ipf" 2>/dev/null; then
			_has_direct=1
		fi
	done
	if [ -f /etc/vpnsplit/user-vpn-ips ] && awk 'NF && $0 !~ /^#/ { found=1; exit } END { exit !found }' /etc/vpnsplit/user-vpn-ips 2>/dev/null; then
		_has_vpn=1
	fi
	_tr_cdir=$(uci -q get dhcp.@dnsmasq[0].confdir 2>/dev/null || true)
	_tr_cdir=${_tr_cdir%/}
	[ -n "$_tr_cdir" ] || _tr_cdir=/etc/dnsmasq.d
	for _df in "$_tr_cdir/user-direct.conf" "$_tr_cdir/direct-psn.conf" "$_tr_cdir/bypass-vpn-domains.conf"; do
		if [ -f "$_df" ] && grep -qE '^(server|nftset)=/' "$_df" 2>/dev/null; then
			_has_direct=1
		fi
	done
	if [ -f "$_tr_cdir/user-vpn.conf" ] && grep -qE '^(server|nftset)=/' "$_tr_cdir/user-vpn.conf" 2>/dev/null; then
		_has_vpn=1
	fi
	[ "$_has_vpn" = 1 ] && [ "$_has_direct" = 0 ] && _vpn_only_split=1
fi

ACTIVE_DEV=""
if [ "$_active_alive" = 1 ]; then
	ACTIVE_DEV=$(vpn_dev "$ACTIVE" 2>/dev/null || echo "$ACTIVE")
fi
if [ "$_active_alive" = 1 ] && [ "$_vpn_only_split" = 0 ] && [ -n "$ACTIVE_DEV" ]; then
	ip route replace default dev "$ACTIVE_DEV" metric 1 2>/dev/null || true
	for _v in $VPNS; do
		_vk=$(vpn_dev "$_v" 2>/dev/null || echo "$_v")
		[ "$_vk" = "$ACTIVE_DEV" ] || ip route del default dev "$_vk" metric 1 2>/dev/null || true
		ip route del default dev "$_vk" metric 5 2>/dev/null || true
	done
else
	for _v in $VPNS; do
		_vk=$(vpn_dev "$_v" 2>/dev/null || echo "$_v")
		ip route del default dev "$_vk" metric 1 2>/dev/null || true
		ip route del default dev "$_vk" metric 5 2>/dev/null || true
	done
fi

for _v in $VPNS; do
	_vk=$(vpn_dev "$_v" 2>/dev/null || true)
	[ -n "$_vk" ] && [ -d "/sys/class/net/$_vk" ] || continue
	_vdns="$(uci -q get "network.${_v}.dns" 2>/dev/null) $(uci -q get "network.${_v}_peer.dns" 2>/dev/null)"
	if [ -f "/etc/vpnsplit/secrets/${_v}.conf" ]; then
		_vdns="$_vdns $(sed -n 's/^[[:space:]]*[Dd][Nn][Ss][[:space:]]*=[[:space:]]*//p' "/etc/vpnsplit/secrets/${_v}.conf" 2>/dev/null)"
	fi
	_vdns="$_vdns $(iface_runtime_dns "$_v")"
	for _dip in $(echo "$_vdns" | tr -d "\"'" | tr ',' ' '); do
		_dip=${_dip%%/*}
		valid_v4 "$_dip" && ip route replace "$_dip" dev "$_vk" 2>/dev/null || true
	done
done

if [ -x /etc/vpnsplit/route.sh ]; then
	/etc/vpnsplit/route.sh || exit 1
fi

RU_DNS=""
GLOBAL_DNS=""
[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf

_n=0; while ip rule del priority 95 2>/dev/null; do _n=$((_n + 1)); [ "$_n" -gt 50 ] && break; done
for _ns in $RU_DNS; do
	valid_v4 "$_ns" && ip rule add to "$_ns" table 200 priority 95 2>/dev/null || true
done

ip route flush table 100 2>/dev/null || true
if [ "$_active_alive" = 1 ] && [ -n "$ACTIVE_DEV" ]; then
	ip route replace default dev "$ACTIVE_DEV" table 100 2>/dev/null || exit 1
fi

_n=0; while ip rule del priority 94 2>/dev/null; do _n=$((_n + 1)); [ "$_n" -gt 50 ] && break; done
for _ns in $GLOBAL_DNS; do
	valid_v4 "$_ns" && ip rule add to "$_ns" lookup 100 priority 94 2>/dev/null || true
done

[ -x /etc/hotplug.d/iface/30-pc-bypass ] && ACTION=ifup . /etc/hotplug.d/iface/30-pc-bypass >/dev/null 2>&1 || true
exit 0
EOF
}

ensure_dns_mode_sh() {
	write_if_missing /etc/vpnsplit/dns-mode.sh 755 << 'EOF'
#!/bin/sh
# Switch dnsmasq upstream resolvers:
#   tunnel: Russian zones (.ru/.su/.xn--p1ai) via RU_DNS, everything else via GLOBAL_DNS
#   direct: all names via RU_DNS (when WAN is the active path)
#   full:   all names via GLOBAL_DNS (when 36-pilot-fullvpn.nft is active)
MODE=$1
FORCE=$2
FLAG=/tmp/vpnsplit.dns-mode

valid_v4() {
	case "$1" in ""|*[!0-9.]*|*..*|.*|*.) return 1 ;; esac
	case "$1" in *.*.*.*.*) return 1 ;; *.*.*.*) ;; *) return 1 ;; esac
	_o1=${1%%.*}; _r1=${1#*.}
	_o2=${_r1%%.*}; _r2=${_r1#*.}
	_o3=${_r2%%.*}; _o4=${_r2#*.}
	case "$_o4" in *.*) return 1 ;; esac
	for _o in "$_o1" "$_o2" "$_o3" "$_o4"; do
		case "$_o" in ""|*[!0-9]*) return 1 ;; esac
		[ "${#_o}" -le 3 ] || return 1
		[ "$_o" -le 255 ] 2>/dev/null || return 1
	done
	return 0
}

RU_DNS=""
GLOBAL_DNS=""
[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf

if [ -z "$RU_DNS" ]; then
	_i=0
	_wan=""
	while _zname=$(uci -q get "firewall.@zone[$_i].name" 2>/dev/null) && [ -n "$_zname" ] && [ "$_i" -lt 32 ]; do
		if [ "$_zname" = "wan" ]; then
			_wan=$(uci -q get "firewall.@zone[$_i].network" 2>/dev/null | awk '{print $1}')
			[ -n "$_wan" ] && break
		fi
		_i=$((_i + 1))
	done
	[ -n "$_wan" ] || _wan="wan"
	_wdns=$(uci -q get "network.${_wan}.dns" 2>/dev/null)
	for _ip in $_wdns; do
		valid_v4 "$_ip" && RU_DNS="${RU_DNS:+$RU_DNS }$_ip"
	done
fi

if [ -z "$GLOBAL_DNS" ]; then
	for _line in $(uci -q show network 2>/dev/null | grep '\.dns='); do
		case "$_line" in network.lan.*|network.wan.*|network.wan6.*) continue ;; esac
		for _ip in $(echo "${_line#*=}" | tr -d "\"'" | tr ',' ' '); do
			valid_v4 "$_ip" && GLOBAL_DNS="${GLOBAL_DNS:+$GLOBAL_DNS }$_ip"
		done
	done
fi

[ "$MODE" = "tunnel" ] && [ -f /etc/nftables.d/36-pilot-fullvpn.nft ] && MODE="full"
case "$MODE" in
	tunnel|direct|full) ;;
	*)
		echo "usage: dns-mode.sh tunnel|direct|full [force]" >&2
		exit 1
		;;
esac

cur=$(cat "$FLAG" 2>/dev/null)
[ "$cur" = "$MODE" ] && [ "$FORCE" != "force" ] && exit 0

case "$MODE" in
	full)
		if [ -n "$GLOBAL_DNS" ]; then
			uci -q delete dhcp.@dnsmasq[0].server
			for ns in $GLOBAL_DNS; do uci add_list dhcp.@dnsmasq[0].server="$ns" || exit 1; done
			uci set dhcp.@dnsmasq[0].noresolv='1' || exit 1
			uci set dhcp.@dnsmasq[0].strictorder='0' || exit 1
		else
			[ -n "$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null)" ] || uci set dhcp.@dnsmasq[0].noresolv='0' || exit 1
		fi
		;;
	tunnel)
		if [ -n "$GLOBAL_DNS" ]; then
			uci -q delete dhcp.@dnsmasq[0].server
			for ns in $RU_DNS; do
				for zone in ru su xn--p1ai; do
					uci add_list dhcp.@dnsmasq[0].server="/$zone/$ns" || exit 1
				done
			done
			for ns in $GLOBAL_DNS; do
				uci add_list dhcp.@dnsmasq[0].server="$ns" || exit 1
			done
			uci set dhcp.@dnsmasq[0].noresolv='1' || exit 1
			uci set dhcp.@dnsmasq[0].strictorder='0' || exit 1
		else
			[ -n "$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null)" ] || uci set dhcp.@dnsmasq[0].noresolv='0' || exit 1
		fi
		;;
	direct)
		if [ -n "$RU_DNS" ]; then
			uci -q delete dhcp.@dnsmasq[0].server
			for ns in $RU_DNS; do
				uci add_list dhcp.@dnsmasq[0].server="$ns" || exit 1
			done
			uci set dhcp.@dnsmasq[0].noresolv='1' || exit 1
			uci set dhcp.@dnsmasq[0].strictorder='0' || exit 1
		else
			[ -n "$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null)" ] || uci set dhcp.@dnsmasq[0].noresolv='0' || exit 1
		fi
		;;
esac

uci commit dhcp || { echo "uci commit dhcp failed" >&2; exit 1; }
if command -v dnsmasq >/dev/null 2>&1; then
	dnsmasq --test >/dev/null 2>&1 || { echo "dnsmasq config check failed" >&2; exit 1; }
fi
/etc/init.d/dnsmasq restart >/dev/null 2>&1 || { echo "dnsmasq restart failed" >&2; exit 1; }
echo "$MODE" > "$FLAG" || { echo "cannot write dns-mode flag" >&2; exit 1; }
logger -t vpn-failover "dns mode $MODE" >/dev/null 2>&1 || true
exit 0
EOF
	[ $? -eq 0 ] || return 1
	sync_sysupgrade_conf || return 1
}

ensure_hotplugs() {
	write_if_missing /etc/hotplug.d/iface/31-vpnsplit 755 << 'EOF'
#!/bin/sh
[ "$ACTION" = "ifup" ] && [ -x /etc/vpnsplit/route.sh ] && /etc/vpnsplit/route.sh
exit 0
EOF
	write_if_missing /etc/hotplug.d/iface/40-vpnsplit-routes 755 << 'EOF'
#!/bin/sh
[ "$ACTION" = "ifup" ] || exit 0
[ -x /etc/vpnsplit/tunnel-routes.sh ] || exit 0
_match=0
_i=0
while _zname=$(uci -q get "firewall.@zone[$_i].name" 2>/dev/null) && [ -n "$_zname" ] && [ "$_i" -lt 32 ]; do
	if [ "$_zname" = "wan" ]; then
		case " $(uci -q get "firewall.@zone[$_i].network" 2>/dev/null) " in *" $INTERFACE "*) _match=1; break ;; esac
	fi
	_i=$((_i + 1))
done
if [ "$_match" = 0 ]; then
	case "$(uci -q get "network.${INTERFACE}.proto" 2>/dev/null)" in
		amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray) _match=1 ;;
	esac
fi
if [ "$_match" = 0 ] && { [ -n "$(uci -q get "network.${INTERFACE}_peer" 2>/dev/null)" ] || [ -n "$(uci -q get "network.${INTERFACE}.private_key" 2>/dev/null)" ]; }; then
	_match=1
fi
[ "$_match" = 1 ] && /etc/vpnsplit/tunnel-routes.sh
exit 0
EOF
	write_if_missing /etc/hotplug.d/iface/41-awg-restart 755 << 'EOF'
#!/bin/sh
[ "$ACTION" = "ifup" ] || exit 0
_is_wan=0
_i=0
while _zname=$(uci -q get "firewall.@zone[$_i].name" 2>/dev/null) && [ -n "$_zname" ] && [ "$_i" -lt 32 ]; do
	if [ "$_zname" = "wan" ]; then
		case " $(uci -q get "firewall.@zone[$_i].network" 2>/dev/null) " in *" $INTERFACE "*) _is_wan=1; break ;; esac
	fi
	_i=$((_i + 1))
done
[ "$_is_wan" = 1 ] || [ "$INTERFACE" = "wan" ] || exit 0
_vpns=$(uci -q show network 2>/dev/null | awk -F'[.=]' '$3=="proto" && $4 ~ /^'\''?(amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray)'\''?$/ {print $2}')
[ -n "$_vpns" ] || exit 0
(
	sleep 3
	for _v in $_vpns; do
		[ "$(uci -q get "network.${_v}.disabled" 2>/dev/null)" = 1 ] && continue
		[ "$(uci -q get "network.${_v}.enabled" 2>/dev/null)" = 0 ] && continue
		ifup "$_v" >/dev/null 2>&1 || true
	done
) &
exit 0
EOF
	write_if_missing /etc/hotplug.d/net/99-vpnsplit-routes 755 << 'EOF'
#!/bin/sh
[ "$ACTION" = "add" ] || exit 0
[ -x /etc/vpnsplit/tunnel-routes.sh ] || exit 0
case "$INTERFACE" in ""|-*|wan|wan6|lan|lan[0-9]*|br-*|eth*|wlan*|phy*|lo|*[!A-Za-z0-9_.-]*) exit 0 ;; esac
_is_vpn=0
case "$(uci -q get "network.${INTERFACE}.proto" 2>/dev/null)" in
	amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray) _is_vpn=1 ;;
esac
case "$INTERFACE" in
	pptp-*|l2tp-*) _is_vpn=1 ;;
esac
if [ "$_is_vpn" = 0 ] && { awg show "$INTERFACE" >/dev/null 2>&1 || wg show "$INTERFACE" >/dev/null 2>&1 || [ -e "/sys/class/net/$INTERFACE/tun_flags" ]; }; then
	_is_vpn=1
fi
[ "$_is_vpn" = 1 ] && /etc/vpnsplit/tunnel-routes.sh
exit 0
EOF
}

ensure_watchdog() {
	write_if_missing /etc/vpnsplit/failover.sh 755 << 'EOF'
#!/bin/sh
# Watchdog: monitors configured VPNs dynamically and switches active path on failure/recovery.
TABLE=100
STATE_FILE=/tmp/vpnsplit.active
FORCE_FILE=/etc/vpnsplit/force
FULL_NFT=/etc/nftables.d/36-pilot-fullvpn.nft
INTERVAL=20
FAILS_NEEDED=3
OK_NEEDED=3
MAX_HANDSHAKE_AGE=180
LOG_FILE=/tmp/pilot-failover.log

valid_if() {
	case "$1" in ""|-*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
	[ "${#1}" -le 15 ]
}
valid_v4() {
	case "$1" in ""|*[!0-9.]*|*..*|.*|*.) return 1 ;; esac
	case "$1" in *.*.*.*.*) return 1 ;; *.*.*.*) ;; *) return 1 ;; esac
	_o1=${1%%.*}; _r1=${1#*.}
	_o2=${_r1%%.*}; _r2=${_r1#*.}
	_o3=${_r2%%.*}; _o4=${_r2#*.}
	case "$_o4" in *.*) return 1 ;; esac
	for _o in "$_o1" "$_o2" "$_o3" "$_o4"; do
		case "$_o" in ""|*[!0-9]*) return 1 ;; esac
		[ "${#_o}" -le 3 ] || return 1
		[ "$_o" -le 255 ] 2>/dev/null || return 1
	done
	return 0
}
log() {
	logger -t vpnfailover "$*" >/dev/null 2>&1 || true
	echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG_FILE" 2>/dev/null || true
	if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE" 2>/dev/null)" -gt 1000 ] 2>/dev/null; then
		tail -n 500 "$LOG_FILE" > "${LOG_FILE}.tmp" 2>/dev/null && mv -f "${LOG_FILE}.tmp" "$LOG_FILE" 2>/dev/null || true
	fi
}
discover_vpns() {
	_out=""
	_add_v() {
		valid_if "$1" || return 0
		case "$1" in wan|wan6|lan|lan[0-9]*|br-*|pppoe-*|ifb*|teql*|erspan*|gretap*|ip6gre*|veth*|docker*|lo|direct|eth*|wlan*|phy*|sit*|gre*|ip6tnl*|bonding_masters|dummy*) return 0 ;; esac
		case " $_out " in *" $1 "*) ;; *) _out="${_out:+$_out }$1" ;; esac
	}
	_sifs=$IFS; IFS='
'
	for _c in $(uci -q show network 2>/dev/null | awk -F'[.=]' '
		$2 == "loopback" || $2 == "lan" || $2 == "" { next }
		$2 ~ /_peer$/ { b=substr($2, 1, length($2)-5); if (b != "") peers[b]=1; next }
		$3 == "" && $4 ~ /^'\''?interface'\''?$/ { ifx[$2]=1; next }
		$3 == "proto" && $4 ~ /^'\''?(amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray)'\''?$/ { found[$2]=1; ifx[$2]=1; next }
		$3 == "private_key" { found[$2]=1; ifx[$2]=1; next }
		END { for (b in peers) if (b in ifx) found[b]=1; for (k in found) print k }
	'); do
		_add_v "$_c"
	done
	IFS=$_sifs
	for _p in /sys/class/net/*; do
		[ -e "$_p" ] || continue
		_c=${_p##*/}
		case " $_out " in *" $_c "*) continue ;; esac
		if awg show "$_c" >/dev/null 2>&1 || wg show "$_c" >/dev/null 2>&1 || [ -e "/sys/class/net/$_c/tun_flags" ]; then
			_add_v "$_c"
		fi
	done
	echo "$_out"
}
vpn_dev() {
	_vd=$1
	[ -d "/sys/class/net/$_vd" ] && { echo "$_vd"; return 0; }
	_vd_pr=$(uci -q get "network.${_vd}.proto" 2>/dev/null)
	case "$_vd_pr" in
		pptp|l2tp)
			_vd_st=""
			if command -v ubus >/dev/null 2>&1; then
				_vd_st=$(ubus call "network.interface.$_vd" status 2>/dev/null)
			fi
			[ -z "$_vd_st" ] && command -v ifstatus >/dev/null 2>&1 && _vd_st=$(ifstatus "$_vd" 2>/dev/null)
			if [ -n "$_vd_st" ]; then
				_vd_l3=$(printf '%s\n' "$_vd_st" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk '
					/"up"[[:space:]]*:[[:space:]]*true/ { up=1 }
					/"l3_device"[[:space:]]*:/ { if (l3=="") { s=$0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3=s } }
					END { if (up==1 && l3!="") print l3 }
				')
				if [ -n "$_vd_l3" ] && [ -d "/sys/class/net/$_vd_l3" ]; then
					echo "$_vd_l3"
					return 0
				fi
			fi
			[ -d "/sys/class/net/${_vd_pr}-${_vd}" ] && { echo "${_vd_pr}-${_vd}"; return 0; }
			;;
	esac
	_vd_cfg=$(uci -q get "network.${_vd}.device" 2>/dev/null)
	[ -n "$_vd_cfg" ] && [ -d "/sys/class/net/$_vd_cfg" ] && { echo "$_vd_cfg"; return 0; }
	return 1
}
has_fresh_handshake() {
	_dev=$(vpn_dev "$1" 2>/dev/null) || return 1
	[ -d "/sys/class/net/$_dev" ] || return 1
	_pr=$(uci -q get "network.$1.proto" 2>/dev/null)
	case "$_pr" in
		openvpn|tun|pptp|l2tp|xray)
			_hf_probes=$(vpn_probes "$1")
			[ -n "$_hf_probes" ] || _hf_probes="208.67.222.222 94.140.14.14"
			for _hf_p in $_hf_probes; do
				ping -I "$_dev" -c 1 -W 3 "$_hf_p" >/dev/null 2>&1 && return 0
			done
			return 1
			;;
	esac
	[ -e "/sys/class/net/$_dev/tun_flags" ] && return 0
	_hs=$(awg show "$_dev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	if [ -z "$_hs" ] || [ "$_hs" -eq 0 ] 2>/dev/null; then
		_hs=$(wg show "$_dev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	fi
	if [ -n "$_hs" ] && [ "$_hs" -gt 0 ] 2>/dev/null; then
		_now=$(date +%s)
		[ $((_now - _hs)) -le "$MAX_HANDSHAKE_AGE" ]
		return $?
	fi
	return 1
}
vpn_probes() {
	_dev=$1
	_cands=""
	_raw="$(uci -q get "network.${_dev}.dns" 2>/dev/null) $(uci -q get "network.${_dev}_peer.dns" 2>/dev/null)"
	[ -f "/etc/vpnsplit/secrets/${_dev}.conf" ] && _raw="$_raw $(sed -n 's/^[[:space:]]*[Dd][Nn][Ss][[:space:]]*=[[:space:]]*//p' "/etc/vpnsplit/secrets/${_dev}.conf" 2>/dev/null)"
	_vp_pr=$(uci -q get "network.${_dev}.proto" 2>/dev/null | tr -d "'")
	case "$_vp_pr" in
		pptp|l2tp|openvpn|tun|xray)
			_vp_st=""
			if command -v ubus >/dev/null 2>&1; then
				_vp_st=$(ubus call "network.interface.$_dev" status 2>/dev/null)
			fi
			[ -z "$_vp_st" ] && command -v ifstatus >/dev/null 2>&1 && _vp_st=$(ifstatus "$_dev" 2>/dev/null)
			if [ -n "$_vp_st" ]; then
				_vp_ifdns=$(printf '%s\n' "$_vp_st" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk '
					BEGIN { in_inact=0; depth=0; in_dns=0; out="" }
					{
						line=$0
						ob=gsub(/\{/, "{", line); cb=gsub(/\}/, "}", line)
						if (!in_inact && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) { in_inact=1; idp=depth+ob-cb }
						if (!in_inact) {
							if ($0 ~ /"dns-server"[[:space:]]*:[[:space:]]*\[/) in_dns=1
							else if (in_dns) {
								if ($0 ~ /\]/) in_dns=0
								else if ($0 ~ /"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/) {
									s=$0; sub(/[^"]*"/, "", s); sub(/".*/, "", s)
									out = (out == "" ? s : out " " s)
								}
							}
						}
						depth += ob - cb
						if (in_inact && depth < idp) in_inact=0
					}
					END { print out }
				')
				_raw="$_raw $_vp_ifdns"
			fi
			;;
	esac
	if [ -f /etc/vpnsplit/dns.conf ]; then
		_gl=$(sed -n 's/^[[:space:]]*GLOBAL_DNS[[:space:]]*=[[:space:]]*["'\'']\{0,1\}\([^"'\'']*\)["'\'']\{0,1\}.*/\1/p' /etc/vpnsplit/dns.conf 2>/dev/null | head -1)
		_raw="$_raw $_gl"
	fi
	for _ip in $(echo "$_raw" | tr -d "\"'" | tr ',' ' '); do
		_ip=${_ip%%/*}
		valid_v4 "$_ip" || continue
		case "$_ip" in 127.*|0.*|169.254.*) continue ;; esac
		case " $_cands " in *" $_ip "*) ;; *) _cands="${_cands:+$_cands }$_ip" ;; esac
	done
	echo "$_cands"
}
is_xray_dev() {
	_dev=$1
	[ "$(uci -q get "network.${_dev}.proto" 2>/dev/null)" = "xray" ] && return 0
	[ -f /etc/xray/config.json ] && grep -q "\"$_dev\"" /etc/xray/config.json 2>/dev/null && return 0
	return 1
}
check_dev() {
	_dev=$1
	if is_xray_dev "$_dev"; then
		[ -d "/sys/class/net/$_dev" ] || return 1
		if [ -x /etc/init.d/xray ]; then
			[ "$(/etc/init.d/xray status 2>/dev/null)" = "running" ] || return 1
		fi
		_probes=$(vpn_probes "$_dev")
		[ -n "$_probes" ] || _probes="208.67.222.222 94.140.14.14"
		if command -v curl >/dev/null 2>&1; then
			for _p in $_probes; do
				curl --interface "$_dev" --connect-timeout 2 -m 3 -s -o /dev/null "http://${_p}:53/" >/dev/null 2>&1
				case "$?" in
					0|51|52|56|60) return 0 ;;
				esac
				curl --interface "$_dev" --connect-timeout 2 -m 3 -s -o /dev/null "https://${_p}/" >/dev/null 2>&1
				case "$?" in
					0|51|52|56|60) return 0 ;;
				esac
			done
			return 1
		fi
		[ -f "/tmp/pilot-xray-ok.$_dev" ] && return 0
		return 1
	fi
	_cd_pr=$(uci -q get "network.${_dev}.proto" 2>/dev/null | tr -d "'")
	case "$_cd_pr" in
		openvpn|tun|pptp|l2tp|xray)
			_probes=$(vpn_probes "$_dev")
			[ -n "$_probes" ] || _probes="208.67.222.222 94.140.14.14"
			_kdev=$(vpn_dev "$_dev" 2>/dev/null || echo "$_dev")
			for _p in $_probes; do
				ping -I "$_kdev" -c 1 -W 3 "$_p" >/dev/null 2>&1 && return 0
			done
			return 1
			;;
	esac
	has_fresh_handshake "$_dev" || return 1
	_probes=$(vpn_probes "$_dev")
	[ -n "$_probes" ] || return 0
	_kdev=$(vpn_dev "$_dev" 2>/dev/null || echo "$_dev")
	for _p in $_probes; do
		ping -I "$_kdev" -c 1 -W 3 "$_p" >/dev/null 2>&1 && return 0
	done
	return 1
}
wan_gw_dev() {
	_vpns=$1
	(ip -4 route show 0.0.0.0/0 table main 2>/dev/null; ip route show table main 2>/dev/null) | awk -v tuns=" $_vpns " '
		/^default|^0\.0\.0\.0\/0/ {
			gw=""; dv=""
			for (i=1; i<=NF; i++) {
				if ($i=="via" && i<NF) gw=$(i+1)
				if ($i=="dev" && i<NF) dv=$(i+1)
			}
			if (dv != "" && gw != "" && index(tuns, " " dv " ") == 0 && dv !~ /^(pptp|l2tp)-/) { print dv "|" gw; exit }
		}'
}
set_active() {
	_target=$1
	_reason=$2
	echo "$_target" > "$STATE_FILE"
	[ -x /etc/vpnsplit/tunnel-routes.sh ] && /etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
	if [ -x /etc/vpnsplit/dns-mode.sh ] && [ ! -f "$FULL_NFT" ]; then
		case "$_target" in
			wan|direct) /etc/vpnsplit/dns-mode.sh direct >/dev/null 2>&1 || true ;;
			*) /etc/vpnsplit/dns-mode.sh tunnel >/dev/null 2>&1 || true ;;
		esac
	fi
	[ -x /etc/vpnsplit/zapret-lastresort.sh ] && /etc/vpnsplit/zapret-lastresort.sh "$_target" >/dev/null 2>&1 || true
	log "switched active path -> $_target ($_reason)"
}

[ -x /etc/vpnsplit/tunnel-routes.sh ] && /etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
cur=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' "$STATE_FILE" 2>/dev/null)
valid_if "$cur" || cur=""
if [ -z "$cur" ]; then
	_f=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' "$FORCE_FILE" 2>/dev/null)
	if valid_if "$_f"; then
		set_active "$_f" "startup: forced=$_f"
	else
		_chosen=""
		for _v in $(discover_vpns); do
			if has_fresh_handshake "$_v"; then _chosen=$_v; break; fi
		done
		if [ -n "$_chosen" ]; then
			set_active "$_chosen" "startup: vpn healthy"
		else
			set_active direct "startup: no live vpn"
		fi
	fi
fi
[ -x /etc/vpnsplit/zapret-lastresort.sh ] && /etc/vpnsplit/zapret-lastresort.sh "$(cat "$STATE_FILE" 2>/dev/null)" >/dev/null 2>&1 || true

fail_count=0
ok_count=0
while true; do
	cur=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' "$STATE_FILE" 2>/dev/null)
	forced=$(sed -n '1{s/\r$//; s/[[:space:]]*$//; p;}' "$FORCE_FILE" 2>/dev/null)
	valid_if "$forced" || forced=""
	if [ -n "$forced" ] && [ "$forced" != "when_healthy" ]; then
		if [ "$cur" != "$forced" ]; then
			set_active "$forced" "manual force=$forced"
		else
			[ -x /etc/vpnsplit/zapret-lastresort.sh ] && /etc/vpnsplit/zapret-lastresort.sh "$forced" >/dev/null 2>&1 || true
		fi
		fail_count=0; ok_count=0
		sleep "$INTERVAL"
		continue
	fi
	_vpns=$(discover_vpns)
	_alive_vpn=""
	for _v in $_vpns; do
		if check_dev "$_v"; then _alive_vpn=$_v; break; fi
	done
	if [ -n "$_alive_vpn" ]; then
		ok_count=$((ok_count + 1))
	else
		ok_count=0
	fi
	if [ "$forced" = "when_healthy" ] && [ -n "$_alive_vpn" ]; then
		rm -f "$FORCE_FILE"
		set_active "$_alive_vpn" "vpn healthy after when_healthy"
		fail_count=0; ok_count=0
		sleep "$INTERVAL"
		continue
	fi
	case "$cur" in
		""|wan|direct)
			if [ "$ok_count" -ge "$OK_NEEDED" ] && [ -n "$_alive_vpn" ]; then
				set_active "$_alive_vpn" "vpn recovered"
				fail_count=0; ok_count=0
			fi
			;;
		*)
			if check_dev "$cur"; then
				fail_count=0
			else
				fail_count=$((fail_count + 1))
				log "vpn $cur check failed ($fail_count/$FAILS_NEEDED)"
				if [ "$fail_count" -ge "$FAILS_NEEDED" ]; then
					if [ -n "$_alive_vpn" ]; then
						set_active "$_alive_vpn" "switched to healthy vpn"
					elif [ ! -f "$FULL_NFT" ]; then
						set_active direct "all vpns down"
					fi
					fail_count=0; ok_count=0
				fi
			fi
			;;
	esac
	sleep "$INTERVAL"
done
EOF
	_had_init=0
	[ -e /etc/init.d/vpnfailover ] && _had_init=1
	write_if_missing /etc/init.d/vpnfailover 755 << 'EOF'
#!/bin/sh /etc/rc.common
# Watchdog that keeps the split-tunnel pointed at a working tunnel.

START=97
STOP=11
USE_PROCD=1

start_service() {
	procd_open_instance failover
	procd_set_param command /bin/sh /etc/vpnsplit/failover.sh
	procd_set_param respawn 3600 10 0
	procd_set_param stderr 1
	procd_close_instance
}
EOF
	if [ -x /etc/init.d/vpnfailover ]; then
		if [ "$_had_init" = 0 ] || ! /etc/init.d/vpnfailover enabled >/dev/null 2>&1; then
			/etc/init.d/vpnfailover enable >/dev/null 2>&1 || return 1
			/etc/init.d/vpnfailover start >/dev/null 2>&1 || return 1
		elif ! pgrep -f '/etc/vpnsplit/failover.sh' >/dev/null 2>&1; then
			/etc/init.d/vpnfailover start >/dev/null 2>&1 || true
		fi
	fi
}

ensure_vpn_scripts() {
	ensure_route_sh || return 1
	ensure_tunnel_routes_sh || return 1
	ensure_hotplugs || return 1
	ensure_watchdog || return 1
	if [ -e /etc/hotplug.d/iface/30-pc-bypass ]; then
		ensure_bypass_hook || return 1
	fi
	sync_sysupgrade_conf || return 1
}

ensure_bypass_hook() {
	write_versioned_script /etc/hotplug.d/iface/30-pc-bypass 755 2 bypass "77d527e941a5a3f0ba37674a5584913d 9fade3f37c3032103540bca86207fda4 4dbb019c17d2a051364bf8ffab22312a" << 'EOF'
#!/bin/sh
# pilot-script-ver: 2
# Bypass VPN (direct via WAN) for selected LAN devices.
# To add/remove a device, edit the BYPASS_IPS list below (space-separated).
BYPASS_IPS=""

[ "$ACTION" = "ifup" ] && {
	_bv_noglob=0
	case "$-" in *f*) _bv_noglob=1 ;; esac
	set -f
	_vpns=$(uci -q show network 2>/dev/null | sed "s/'//g" | awk -F'[.=]' '
		$3=="proto" && ($4=="amneziawg" || $4=="wireguard" || $4=="openvpn" || $4=="wg" || $4=="tun" || $4=="pptp" || $4=="l2tp" || $4=="xray") { printf "%s ", $2 }
	')
	for _bv_n in $_vpns; do
		_bv_d=$(uci -q get "network.${_bv_n}.device" 2>/dev/null | tr -d "'")
		[ -n "$_bv_d" ] && _vpns="$_vpns $_bv_d"
		_bv_p=$(uci -q get "network.${_bv_n}.proto" 2>/dev/null | tr -d "'")
		case "$_bv_p" in
			pptp|l2tp) _vpns="$_vpns ${_bv_p}-${_bv_n}" ;;
		esac
	done
	set +f
	for _bv_k in /sys/class/net/wg* /sys/class/net/awg* /sys/class/net/tun* /sys/class/net/tap*; do
		[ -e "$_bv_k" ] || continue
		_vpns="$_vpns ${_bv_k##*/}"
	done
	if [ "$_bv_noglob" = 1 ]; then set -f; else set +f; fi
	_ml=$( (ip -4 route show 0.0.0.0/0 table main 2>/dev/null; ip route show table main 2>/dev/null) | awk -v tuns=" $_vpns " '
		/^default|^0\.0\.0\.0\/0/ {
			gw=""; dv=""
			for (i=1; i<=NF; i++) {
				if ($i=="via" && i<NF) gw=$(i+1)
				if ($i=="dev" && i<NF) dv=$(i+1)
			}
			if (dv == "" || dv ~ /^(wg|awg|tun|tap)/ || dv ~ /^(pptp|l2tp)-/) next
			if (index(tuns, " " dv " ") > 0) next
			if (gw != "" && gw != "0.0.0.0") { print dv "|" gw; exit }
			if (dv ~ /^pppoe-/ || dv ~ /^ppp[0-9]/) { print dv "|"; exit }
		}')
	WAN_DEV=${_ml%%|*}
	WAN_GW=${_ml#*|}
	if [ -n "$WAN_DEV" ] && [ -n "$WAN_GW" ] && [ "$WAN_GW" != "0.0.0.0" ]; then
		ip route replace table 200 default via "$WAN_GW" dev "$WAN_DEV" 2>/dev/null || exit 1
	elif [ -n "$WAN_DEV" ]; then
		case "$WAN_DEV" in
			pppoe-*|ppp[0-9]*) ip route replace table 200 default dev "$WAN_DEV" 2>/dev/null || exit 1 ;;
		esac
	fi
	if [ -n "$WAN_DEV" ]; then
		for ip in $BYPASS_IPS; do
			ip rule del from "$ip/32" table 200 2>/dev/null || true
			ip rule add from "$ip/32" table 200 priority 100 2>/dev/null || exit 1
		done
	fi

}
EOF
	[ $? -eq 0 ] || return 1
	sync_sysupgrade_conf || return 1
}

ensure_nft_split_sets() {
	_lan_dev=$(uci -q get network.lan.device 2>/dev/null)
	case "$_lan_dev" in ""|-*|*[!A-Za-z0-9_.-]*) _lan_dev="br-lan" ;; esac
	write_if_missing /etc/nftables.d/31-vpnsplit-direct.nft 644 << EOF
# Managed by RouterPilot. Names that must go direct via the provider.
# Filled by dnsmasq (nftset=) from direct domain lists.
set direct4 {
	type ipv4_addr
	timeout 12h
	size 4096
}

chain vpnsplit_direct {
	type filter hook prerouting priority mangle; policy accept;
	iifname "$_lan_dev" ip daddr @direct4 counter meta mark set 0x200
}
EOF
	write_if_missing /etc/nftables.d/34-pilot-vpn.nft 644 << EOF
# Managed by RouterPilot. Names forced through the VPN.
# Filled by dnsmasq (nftset=) from VPN domain lists.
set vpn4 {
	type ipv4_addr
	timeout 12h
	size 4096
}

chain pilot_vpn {
	type filter hook prerouting priority -149; policy accept;
	iifname "$_lan_dev" ip daddr @vpn4 counter meta mark set 0x100
}
EOF
	if ! nft list set inet fw4 direct4 >/dev/null 2>&1 || ! nft list set inet fw4 vpn4 >/dev/null 2>&1; then
		fw4 reload >/dev/null 2>&1 || { echo "fw4 reload failed" >&2; return 1; }
	fi
}

probe_required_proto() {
	_prp=$(uci -q get "network.$1.proto" 2>/dev/null | tr -d "'")
	case "$_prp" in
		openvpn|tun|pptp|l2tp|xray) return 0 ;;
	esac
	return 1
}

vpn_has_fresh_handshake() {
	_vh_if=$1
	_vh_kdev=$(vpn_netdev "$_vh_if" 2>/dev/null || true)
	[ -n "$_vh_kdev" ] && [ -d "/sys/class/net/$_vh_kdev" ] || return 1
	if [ "$(vpn_type "$_vh_if")" = xray ]; then
		[ "$(xray_service_state)" = running ]
		return $?
	fi
	_vh_pr=$(uci -q get "network.${_vh_if}.proto" 2>/dev/null)
	case "$_vh_pr" in
		openvpn|tun|pptp|l2tp|xray)
			_vh_probes=$(vpn_dns_candidates "$_vh_if" 2>/dev/null || true)
			[ -n "$_vh_probes" ] || _vh_probes="208.67.222.222 94.140.14.14"
			for _vh_p in $_vh_probes; do
				ping -c 1 -W 3 -I "$_vh_kdev" "$_vh_p" >/dev/null 2>&1 && return 0
			done
			return 1
			;;
	esac
	[ -e "/sys/class/net/$_vh_kdev/tun_flags" ] && return 0
	_vh_hs=$(awg show "$_vh_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	if [ -z "$_vh_hs" ] || [ "$_vh_hs" -eq 0 ] 2>/dev/null; then
		_vh_hs=$(wg show "$_vh_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	fi
	if [ -n "$_vh_hs" ] && [ "$_vh_hs" -gt 0 ] 2>/dev/null; then
		_vh_now=$(date +%s)
		[ $((_vh_now - _vh_hs)) -lt "$HANDSHAKE_MAX_AGE" ]
		return $?
	fi
	return 1
}

ensure_active_state() {
	_eas_cur=$(read_ifname_file /tmp/vpnsplit.active)
	[ -n "$_eas_cur" ] && return 0
	_eas_forced=$(read_ifname_file /etc/vpnsplit/force)
	_eas_tuns=$(list_vpns)
	_eas_pick=""
	case "$_eas_forced" in
		wan|direct) _eas_pick="$_eas_forced" ;;
		*)
			if [ -n "$_eas_forced" ]; then
				case " $_eas_tuns " in *" $_eas_forced "*) _eas_pick="$_eas_forced" ;; esac
			fi
			;;
	esac
	if [ -z "$_eas_pick" ]; then
		for _eas_v in $_eas_tuns; do
			if vpn_has_fresh_handshake "$_eas_v"; then
				_eas_pick="$_eas_v"
				break
			fi
		done
	fi
	if [ -z "$_eas_pick" ] && [ -f "$FULL_NFT" ] && [ -n "$_eas_tuns" ]; then
		for _eas_v in $_eas_tuns; do
			_eas_kd=$(vpn_netdev "$_eas_v" 2>/dev/null || true)
			[ -n "$_eas_kd" ] && [ -d "/sys/class/net/$_eas_kd" ] && { _eas_pick="$_eas_v"; break; }
		done
		[ -n "$_eas_pick" ] || _eas_pick=${_eas_tuns%% *}
	fi
	[ -n "$_eas_pick" ] || _eas_pick="direct"
	echo "$_eas_pick" > /tmp/vpnsplit.active
}

detach_vpn_key() {
	_dv_if=$1
	valid_ifname "$_dv_if" || return 1
	uci -q get "network.$_dv_if" >/dev/null 2>&1 || uci -q get "network.$_dv_if.proto" >/dev/null 2>&1 || uci -q get "network.$_dv_if.private_key" >/dev/null 2>&1 || return 0
	ifdown "$_dv_if" >/dev/null 2>&1 || true
	for _dv_opt in private_key addresses listen_port awg_jc awg_jmin awg_jmax awg_s1 awg_s2 awg_s3 awg_s4 awg_h1 awg_h2 awg_h3 awg_h4 awg_i1 awg_i2 awg_i3 awg_i4 awg_i5 awg_header_protection_key awg_content_padding_addition awg_rekey_after_time awg_rekey_timeout awg_reject_after_time awg_keepalive_timeout awg_max_handshake_attempts; do
		uci -q delete "network.$_dv_if.$_dv_opt"
	done
	for _dv_popt in public_key preshared_key endpoint_host endpoint_port persistent_keepalive route_allowed_ips allowed_ips; do
		uci -q delete "network.${_dv_if}_peer.$_dv_popt"
	done
	uci -q delete "network.${_dv_if}_peer"
	_dv_g=0
	while [ "$_dv_g" -lt 64 ] && uci -q get "network.@amneziawg_${_dv_if}[0]" >/dev/null 2>&1; do
		uci -q delete "network.@amneziawg_${_dv_if}[0]"
		_dv_g=$((_dv_g + 1))
	done
	_dv_g=0
	while [ "$_dv_g" -lt 64 ] && uci -q get "network.@wireguard_${_dv_if}[0]" >/dev/null 2>&1; do
		uci -q delete "network.@wireguard_${_dv_if}[0]"
		_dv_g=$((_dv_g + 1))
	done
	uci commit network >/dev/null 2>&1 || true
	_dv_routes=/etc/vpnsplit/tunnel-routes.sh
	if [ -f "$_dv_routes" ]; then
		if [ "$_dv_if" = awg0 ]; then
			_dv_var=PRIMARY_EP
		elif [ "$_dv_if" = awg1 ]; then
			_dv_var=BACKUP_EP
		else
			_dv_clean=$(printf '%s' "$_dv_if" | tr '[:lower:]' '[:upper:]' | tr '.-' '__')
			_dv_var="${_dv_clean}_EP"
		fi
		_dv_rtmp=$(mktemp "$_dv_routes.XXXXXX")
		if [ -n "$_dv_rtmp" ]; then
			if awk -v name="$_dv_var" 'index($0,name "=")==1 {printf "%s=\047\047\n", name; next} {print}' "$_dv_routes" > "$_dv_rtmp"; then
				chmod 755 "$_dv_rtmp" && mv "$_dv_rtmp" "$_dv_routes"
			else
				rm -f "$_dv_rtmp"
			fi
		fi
	fi
	_dv_forced=$(read_ifname_file /etc/vpnsplit/force)
	_dv_active=$(read_ifname_file /tmp/vpnsplit.active)
	_dv_need_reroute=0
	if [ "$_dv_forced" = "$_dv_if" ]; then
		rm -f /etc/vpnsplit/force 2>/dev/null || true
		_dv_need_reroute=1
	fi
	if [ "$_dv_active" = "$_dv_if" ]; then
		_dv_next=""
		for _dv_cand in $(list_vpns); do
			[ "$_dv_cand" = "$_dv_if" ] && continue
			if vpn_has_fresh_handshake "$_dv_cand"; then
				_dv_next="$_dv_cand"
				break
			fi
		done
		[ -n "$_dv_next" ] || _dv_next="direct"
		echo "$_dv_next" > /tmp/vpnsplit.active
		_dv_need_reroute=1
	fi
	if [ "$_dv_need_reroute" = 1 ]; then
		_dv_cur=$(read_ifname_file /tmp/vpnsplit.active)
		[ -n "$_dv_cur" ] || { ensure_active_state; _dv_cur=$(read_ifname_file /tmp/vpnsplit.active); }
		[ -x /etc/vpnsplit/tunnel-routes.sh ] && /etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
		if [ -x /etc/vpnsplit/dns-mode.sh ]; then
			case "$_dv_cur" in
				wan|direct) /etc/vpnsplit/dns-mode.sh direct force >/dev/null 2>&1 || true ;;
				*) /etc/vpnsplit/dns-mode.sh tunnel force >/dev/null 2>&1 || true ;;
			esac
		fi
		sync_zapret "$_dv_cur"
		drop_lan_flows
	fi
	rm -f /tmp/pilot-tuns.cache /tmp/pilot-exitip
}

# DNS configured on this vpn, not the shared resolver and not a hardcoded address.
# Returns all candidate DNS IPs configured for the interface.
vpn_dns_candidates() {
	_if=$1
	valid_ifname "$_if" || return 1
	_cands=""
	# The router's own addresses on other interfaces (LAN etc.) never answer
	# through the vpn. Pinging them there would report a false failure.
	_own=""
	_tdc_noglob=0
	case "$-" in *f*) _tdc_noglob=1 ;; esac
	set -f
	for _line in $(uci -q show network 2>/dev/null | grep '\.ipaddr='); do
		case "$_line" in "network.${_if}.ipaddr="*) continue ;; esac
		for _oip in $(echo "${_line#*=}" | tr -d "\"'"); do
			_own="$_own ${_oip%%/*}"
		done
	done

	_add_cand() {
		_cip=$1
		_cip=${_cip%%/*}
		_cip=${_cip%%#*}
		# Loopback, "this network", link-local, multicast and broadcast cannot answer via a vpn.
		case "$_cip" in 127.*|0.*|169.254.*|22[4-9].*|23[0-9].*|24[0-9].*|25[0-5].*) return 0 ;; esac
		case " $_own " in *" $_cip "*) return 0 ;; esac
		if valid_ipv4 "$_cip"; then
			case " $_cands " in
				*" $_cip "*) ;;
				*) _cands="${_cands:+$_cands }$_cip" ;;
			esac
		fi
	}

	# 1) network.<if>.dns in UCI
	_raw=$(uci -q get "network.${_if}.dns" 2>/dev/null)
	for _ip in $(echo "$_raw" | tr -d "\"'" | tr ',' ' '); do
		_add_cand "$_ip"
	done

	# 2) VPN or peer config: network.<if>_peer.dns in UCI, or /etc/vpnsplit/secrets/${_if}.conf
	_raw=$(uci -q get "network.${_if}_peer.dns" 2>/dev/null)
	for _ip in $(echo "$_raw" | tr -d "\"'" | tr ',' ' '); do
		_add_cand "$_ip"
	done

	if [ -f "/etc/vpnsplit/secrets/${_if}.conf" ]; then
		_s_dns=$(sed -n -e 's/^[[:space:]]*[Dd][Nn][Ss][[:space:]]*=[[:space:]]*//p' "/etc/vpnsplit/secrets/${_if}.conf" 2>/dev/null)
		for _ip in $(echo "$_s_dns" | tr -d "\"'" | tr ',' ' '); do
			_add_cand "$_ip"
		done
	fi
	if [ -d /etc/vpnsplit/secrets ]; then
		[ "$_tdc_noglob" = 0 ] && set +f
		for _sc in /etc/vpnsplit/secrets/${_if}-*.conf /etc/vpnsplit/secrets/${_if}_*.conf; do
			[ -f "$_sc" ] || continue
			set -f
			_s_dns=$(sed -n -e 's/^[[:space:]]*[Dd][Nn][Ss][[:space:]]*=[[:space:]]*//p' "$_sc" 2>/dev/null)
			for _ip in $(echo "$_s_dns" | tr -d "\"'" | tr ',' ' '); do
				_add_cand "$_ip"
			done
		done
	fi
	set -f

	# 2b) Runtime DNS assigned by peer for PPTP/L2TP/tun/xray (ifstatus/ubus dns-server)
	_tdc_pr=$(uci -q get "network.${_if}.proto" 2>/dev/null)
	case "$_tdc_pr" in
		pptp|l2tp|openvpn|tun|xray)
			_tdc_json=""
			if command -v ubus >/dev/null 2>&1; then
				_tdc_json=$(ubus call "network.interface.$_if" status 2>/dev/null)
			fi
			[ -z "$_tdc_json" ] && command -v ifstatus >/dev/null 2>&1 && _tdc_json=$(ifstatus "$_if" 2>/dev/null)
			if [ -n "$_tdc_json" ]; then
				_tdc_ifdns=$(printf '%s\n' "$_tdc_json" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk -v want_pr="$_tdc_pr" '
					BEGIN { in_inact=0; depth=0; in_dns=0; pr=""; out="" }
					{
						line=$0
						ob=gsub(/\{/, "{", line); cb=gsub(/\}/, "}", line)
						if (!in_inact && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) { in_inact=1; idp=depth+ob-cb }
						if (!in_inact) {
							if (depth == 1 && $0 ~ /"proto"[[:space:]]*:/) {
								s=$0; sub(/.*"proto"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); pr=s
							}
							if ($0 ~ /"dns-server"[[:space:]]*:[[:space:]]*\[/) in_dns=1
							else if (in_dns) {
								if ($0 ~ /\]/) in_dns=0
								else if ($0 ~ /"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/) {
									s=$0; sub(/[^"]*"/, "", s); sub(/".*/, "", s)
									out = (out == "" ? s : out " " s)
								}
							}
						}
						depth += ob - cb
						if (in_inact && depth < idp) in_inact=0
					}
					END { if (pr == want_pr) print out }
				')
				for _ip in $_tdc_ifdns; do
					_add_cand "$_ip"
				done
			fi
			;;
	esac

	# 3) User DNS from /etc/vpnsplit/dns.conf (GLOBAL_DNS, then RU_DNS)
	if [ -f /etc/vpnsplit/dns.conf ]; then
		_gl=$(sed -n -e 's/^[[:space:]]*GLOBAL_DNS[[:space:]]*=[[:space:]]*["'\'']\{0,1\}\([^"'\'']*\)["'\'']\{0,1\}.*/\1/p' /etc/vpnsplit/dns.conf 2>/dev/null | head -1)
		_ru=$(sed -n -e 's/^[[:space:]]*RU_DNS[[:space:]]*=[[:space:]]*["'\'']\{0,1\}\([^"'\'']*\)["'\'']\{0,1\}.*/\1/p' /etc/vpnsplit/dns.conf 2>/dev/null | head -1)
		for _ip in $(echo "$_gl $_ru" | tr -d "\"'" | tr ',' ' '); do
			_add_cand "$_ip"
		done
	fi

	[ "$_tdc_noglob" = 0 ] && set +f
	printf '%s\n' "$_cands"
	[ -n "$_cands" ] && return 0 || return 1
}

# When called without interface name, returns DNS configured across all vpns.
# When called with interface name, returns the primary DNS address.
vpn_dns() {
	_if=$1
	if [ -z "$_if" ]; then
		_all_tdns=""
		for _t in $(list_vpns 2>/dev/null); do
			for _ip in $(vpn_dns_candidates "$_t" 2>/dev/null); do
				case " $_all_tdns " in
					*" $_ip "*) ;;
					*) _all_tdns="${_all_tdns:+$_all_tdns }$_ip" ;;
				esac
			done
		done
		printf '%s\n' "$_all_tdns"
		[ -n "$_all_tdns" ] && return 0 || return 1
	fi
	valid_ifname "$_if" || return 1
	for _first_cand in $(vpn_dns_candidates "$_if" 2>/dev/null); do
		printf '%s\n' "$_first_cand"
		return 0
	done
	return 1
}

# Wait for netifd to bring up a vpn interface and complete a handshake.
wait_vpn_up() {
	t_if=$1
	t_i=0
	while [ $t_i -lt 10 ]; do
		[ -d /sys/class/net/"$t_if" ] && break
		sleep 1
		t_i=$((t_i + 1))
	done
	[ -d /sys/class/net/"$t_if" ] || return 1
	[ -x /etc/vpnsplit/tunnel-routes.sh ] && /etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
	t_tgt=$(vpn_dns "$t_if" 2>/dev/null || true)
	if [ -n "$t_tgt" ]; then
		ping -c 1 -W 1 -I "$t_if" "$t_tgt" >/dev/null 2>&1 &
	fi
	t_i=0
	while [ $t_i -lt 8 ]; do
		t_now=$(date +%s)
		t_hs=$(awg show "$t_if" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
		if [ -z "$t_hs" ] || [ "$t_hs" -eq 0 ] 2>/dev/null; then
			t_hs=$(wg show "$t_if" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
		fi
		if [ -n "$t_hs" ] && [ "$t_hs" -gt 0 ] && [ $((t_now - t_hs)) -lt 180 ]; then
			break
		fi
		sleep 1
		t_i=$((t_i + 1))
	done
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || return 1
	fi
	return 0
}

# Rewrite the nftables include for blocked devices and load the same state
# live as one nft transaction: a device moved from its IP to its MAC is never
# unblocked in between, and the rest of the firewall is not reloaded.
write_block_nft() {
	ips=$(awk 'NF' $BLOCK_LIST 2>/dev/null | tr '\n' ' ' | sed 's/ *$//; s/ /, /g')
	macs=$(awk 'NF' $BLOCK_MACS 2>/dev/null | tr '\n' ' ' | sed 's/ *$//; s/ /, /g')
	R1='iifname "br-lan" ether saddr @pilot_blockmac counter reject with icmpx type admin-prohibited'
	R2='iifname "br-lan" ip saddr @pilot_block4 counter reject with icmpx type admin-prohibited'
	E4=""; [ -n "$ips" ] && E4=" elements = { $ips };"
	EM=""; [ -n "$macs" ] && EM=" elements = { $macs };"
	{
		echo "# Managed by RouterPilot: LAN devices with internet switched off."
		echo "# Keyed by MAC, so a new DHCP address does not lift the block; by IP"
		echo "# only for entries whose MAC was never seen."
		echo "set pilot_block4 { type ipv4_addr;$E4 }"
		echo "set pilot_blockmac { type ether_addr;$EM }"
		echo 'chain pilot_block {'
		echo '	type filter hook forward priority -10; policy accept;'
		echo "	$R1"
		echo "	$R2"
		echo '}'
	} > $BLOCK_NFT
	T=/tmp/pilot-block.$$.nft
	{
		echo 'table inet fw4 {'
		echo '	set pilot_block4 { type ipv4_addr; }'
		echo '	set pilot_blockmac { type ether_addr; }'
		echo '	chain pilot_block { type filter hook forward priority -10; policy accept; }'
		echo '}'
		echo 'flush set inet fw4 pilot_block4'
		echo 'flush set inet fw4 pilot_blockmac'
		[ -n "$ips" ] && echo "add element inet fw4 pilot_block4 { $ips }"
		[ -n "$macs" ] && echo "add element inet fw4 pilot_blockmac { $macs }"
		echo 'flush chain inet fw4 pilot_block'
		echo "add rule inet fw4 pilot_block $R1"
		echo "add rule inet fw4 pilot_block $R2"
	} > $T
	if ! nft -f $T; then
		rm -f $T
		echo "nft rejected the block rules" >&2
		return 1
	fi
	rm -f $T
	return 0
}

# Mode "everything through VPN" turns split vpn off. It runs after the
# RU / direct / mail marking chains and clears the direct mark (0x200) on
# every address, so local networks and the saved "direct" list (user names
# and the built-in PSN set in @direct4) follow the vpn. The list files are
# not deleted; deleting this chain (auto, or any pin) turns the same list
# back on. Still direct: mail ports (the vpn drops them) and devices
# switched to "direct" (routed by source address, not by mark).
# DNS rules are not touched.
FULL_RULES='iifname != "br-lan" return
meta mark != 0x200 return
tcp dport { 143, 465, 587, 993, 995 } return
counter meta mark set 0x0'

full_on() {
	# Stage persistent config; never advertise a mode whose transaction failed.
	P="$FULL_NFT.$$.tmp"
	T=/tmp/pilot-full.$$.nft
	{
		echo '# Managed by RouterPilot: everything through VPN (IPv4).'
		echo 'chain pilot_fullvpn {'
		echo '	type filter hook prerouting priority -148; policy accept;'
		echo "$FULL_RULES" | sed 's/^/	/'
		echo '}'
	} > "$P" || return 1
	{
		echo 'table inet fw4 {'
		echo '	chain pilot_fullvpn { type filter hook prerouting priority -148; policy accept; }'
		echo '}'
		echo 'flush chain inet fw4 pilot_fullvpn'
		echo "$FULL_RULES" | sed 's/^/add rule inet fw4 pilot_fullvpn /'
	} > "$T" || { rm -f "$P" "$T"; return 1; }
	# nft applies the whole batch atomically. Preserve stderr and status;
	# a broad firewall reload must not mask a rejected transaction.
	if ! nft -f "$T"; then
		rm -f "$P" "$T"
		echo "Не удалось применить правила режима «Всё через VPN»." >&2
		return 1
	fi
	rm -f "$T"
	nft list chain inet fw4 pilot_fullvpn >/dev/null || { rm -f "$P"; return 1; }
	mv "$P" "$FULL_NFT" || return 1
	_fo_cdir=$(dnsmasq_confdir)
	for df in "${_fo_cdir}/user-direct.conf" "${_fo_cdir}/bypass-vpn-domains.conf" "${_fo_cdir}/direct-psn.conf" "$DM_DISABLED_DIR/user-direct.conf" "$DM_DISABLED_DIR/bypass-vpn-domains.conf" "$DM_DISABLED_DIR/direct-psn.conf"; do
		[ -f "$df" ] || continue
		sed 's/^\(server=\)/#fullvpn#\1/; s/^\(nftset=\)/#fullvpn#\1/' "$df" > "$df.tmp" && mv "$df.tmp" "$df"
	done
	_fo_noglob=0
	case "$-" in *f*) _fo_noglob=1 ;; esac
	set +f
	for _nmf in /etc/vpnsplit/name-files/*.meta; do
		[ -f "$_nmf" ] || continue
		[ "$(sed -n 's/^target=//p' "$_nmf" | head -n 1)" = direct ] || continue
		_nmb=${_nmf##*/}; _nmb=${_nmb%.meta}
		for _ndf in "${_fo_cdir}/pilot-name-${_nmb}.conf" "$DM_DISABLED_DIR/pilot-name-${_nmb}.conf"; do
			[ -f "$_ndf" ] || continue
			sed 's/^\(server=\)/#fullvpn#\1/; s/^\(nftset=\)/#fullvpn#\1/' "$_ndf" > "$_ndf.tmp" && mv "$_ndf.tmp" "$_ndf"
		done
	done
	[ "$_fo_noglob" = 1 ] && set -f
	nft flush set inet fw4 direct4 2>/dev/null || true
}

full_off() {
	if nft list chain inet fw4 pilot_fullvpn >/dev/null 2>&1; then
		printf 'flush chain inet fw4 pilot_fullvpn\ndelete chain inet fw4 pilot_fullvpn\n' | nft -f - || return 1
	fi
	rm -f "$FULL_NFT" || return 1
	_ff_cdir=$(dnsmasq_confdir)
	for df in "${_ff_cdir}/user-direct.conf" "${_ff_cdir}/bypass-vpn-domains.conf" "${_ff_cdir}/direct-psn.conf" "$DM_DISABLED_DIR/user-direct.conf" "$DM_DISABLED_DIR/bypass-vpn-domains.conf" "$DM_DISABLED_DIR/direct-psn.conf"; do
		[ -f "$df" ] || continue
		sed 's/^#fullvpn#//' "$df" > "$df.tmp" && mv "$df.tmp" "$df"
	done
	_ff_noglob=0
	case "$-" in *f*) _ff_noglob=1 ;; esac
	set +f
	for _ndf in "${_ff_cdir}"/pilot-name-*.conf "$DM_DISABLED_DIR"/pilot-name-*.conf; do
		[ -f "$_ndf" ] || continue
		sed 's/^#fullvpn#//' "$_ndf" > "$_ndf.tmp" && mv "$_ndf.tmp" "$_ndf"
	done
	[ "$_ff_noglob" = 1 ] && set -f || set +f
	return 0
}

# Enumerate active wireless AP netdevs (supports standard phy*-ap*/wlan* as well as Qualcomm ath* and MediaTek ra*/rax*).
# Skips wireless interfaces running in STA/client (managed) or monitor mode when iw info reports type.
list_wifi_aps() {
	_lwa_seen=""
	for _lwa_p in /sys/class/net/br-lan/brif/* /sys/class/net/phy*-ap* /sys/class/net/wlan* /sys/class/net/ath* /sys/class/net/ra[0-9]* /sys/class/net/rax[0-9]*; do
		[ -e "$_lwa_p" ] || [ -L "$_lwa_p" ] || continue
		_lwa_n=${_lwa_p##*/}
		[ -n "$_lwa_n" ] || continue
		case " $_lwa_seen " in *" $_lwa_n "*) continue ;; esac
		_lwa_is_wifi=0
		if [ -d "/sys/class/net/$_lwa_n/wireless" ] || [ -e "/sys/class/net/$_lwa_n/phy80211" ]; then
			_lwa_is_wifi=1
		else
			case "$_lwa_n" in
				phy*-ap*|wlan*|ath*|ra[0-9]*|rax[0-9]*) _lwa_is_wifi=1 ;;
			esac
		fi
		if [ "$_lwa_is_wifi" = 1 ]; then
			_lwa_type=$(iw dev "$_lwa_n" info 2>/dev/null | awk '$1=="type"{print $2; exit}')
			if [ -n "$_lwa_type" ] && [ "$_lwa_type" != "AP" ]; then
				continue
			fi
			_lwa_seen="${_lwa_seen:+$_lwa_seen }$_lwa_n"
			printf '%s\n' "$_lwa_n"
		fi
	done
}

# Emit per-station Wi-Fi counters from client perspective: mac<TAB>client_rx<TAB>client_tx<TAB>bitrate_mbps.
# When $1 == "states", emits W<TAB>mac<TAB>client_rx<TAB>client_tx<TAB>bitrate_mbps<TAB>conn_s<TAB>has64 directly.
# On AP interfaces, iw `tx bytes` is traffic sent to the client (download) and `rx bytes` is upload.
dump_wifi_stations() {
	_dws_mode=${1:-}
	{
		for _dws_ap in $(list_wifi_aps); do
			[ -n "$_dws_ap" ] || continue
			iw dev "$_dws_ap" station dump 2>/dev/null
		done
	} | awk -v mode="$_dws_mode" '
		function flush_sta(   br, has64) {
			if (mac != "" && (has_rx || has_tx)) {
				br = (tx_br > rx_br) ? tx_br : rx_br
				has64 = (has_rx64 && has_tx64) ? 1 : 0
				if (mode == "states") printf "W\t%s\t%.0f\t%.0f\t%d\t%d\t%d\n", mac, tx + 0, rx + 0, br + 0, conn + 0, has64
				else printf "%s\t%.0f\t%.0f\t%d\n", mac, tx + 0, rx + 0, br + 0
			}
		}
		/^Station/ { flush_sta(); mac=tolower($2); rx=0; tx=0; has_rx=0; has_tx=0; has_rx64=0; has_tx64=0; rx_br=0; tx_br=0; conn=0; next }
		/rx bytes64:/ { rx=$3+0; has_rx=1; has_rx64=1; next }
		/tx bytes64:/ { tx=$3+0; has_tx=1; has_tx64=1; next }
		/rx bytes:/ { if (!has_rx) { rx=$3+0; has_rx=1 } next }
		/tx bytes:/ { if (!has_tx) { tx=$3+0; has_tx=1 } next }
		/tx bitrate:/ { tx_br=int($3); next }
		/rx bitrate:/ { rx_br=int($3); next }
		/connected time:/ { conn=int($3); next }
		END { flush_sta() }
	'
}

# Emit single-client wired LAN port hardware counters (works across Qualcomm & MediaTek and bypasses flow_offload).
# When $1 == "states", emits E<TAB>mac<TAB>port<TAB>rx<TAB>tx<TAB>speed_mbps and M<TAB>port<TAB>cnt (for >1 MAC ports).
# Otherwise emits mac<TAB>port_name<TAB>client_rx<TAB>client_tx<TAB>speed_mbps for single-MAC non-Wi-Fi bridge ports.
dump_wired_port_counters() {
	[ -d /sys/class/net/br-lan/brif ] || return 0
	_dwp_mode=${1:-}
	{
		for _dwp_p in /sys/class/net/br-lan/brif/*; do
			[ -e "$_dwp_p" ] || [ -L "$_dwp_p" ] || continue
			_dwp_n=${_dwp_p##*/}
			[ -n "$_dwp_n" ] || continue
			if [ -d "/sys/class/net/$_dwp_n/wireless" ] || [ -e "/sys/class/net/$_dwp_n/phy80211" ]; then
				continue
			fi
			case "$_dwp_n" in
				phy*-ap*|wlan*|ath*|ra[0-9]*|rax[0-9]*) continue ;;
			esac
			[ -r "$_dwp_p/port_no" ] || continue
			read -r _dwp_raw_pno < "$_dwp_p/port_no" 2>/dev/null || continue
			[ -n "$_dwp_raw_pno" ] || continue
			_dwp_pno=$((_dwp_raw_pno)) 2>/dev/null || continue
			read -r _dwp_prx < "/sys/class/net/$_dwp_n/statistics/rx_bytes" 2>/dev/null || continue
			read -r _dwp_ptx < "/sys/class/net/$_dwp_n/statistics/tx_bytes" 2>/dev/null || continue
			case "$_dwp_prx$_dwp_ptx" in
				""|*[!0-9]*) continue ;;
			esac
			_dwp_spd=0
			read -r _dwp_spd < "/sys/class/net/$_dwp_n/speed" 2>/dev/null || _dwp_spd=0
			case "$_dwp_spd" in ""|-*|*[!0-9]*) _dwp_spd=0 ;; esac
			printf 'P\t%d\t%s\t%s\t%s\t%s\n' "$_dwp_pno" "$_dwp_n" "$_dwp_ptx" "$_dwp_prx" "$_dwp_spd"
		done
		_dwp_fdb=""
		if command -v brctl >/dev/null 2>&1; then
			_dwp_fdb=$(brctl showmacs br-lan 2>/dev/null | awk 'NR>1 && $3=="no" && $2 ~ /^[0-9A-Fa-f:]{17}$/ { printf "F\t%d\t%s\n", $1+0, tolower($2) }')
		fi
		if [ -z "$_dwp_fdb" ] && command -v bridge >/dev/null 2>&1; then
			_dwp_fdb=$(bridge fdb show br br-lan 2>/dev/null | awk '!/permanent/ && !/self/ && $1 ~ /^[0-9A-Fa-f:]{17}$/ { for (i=2; i<NF; i++) if ($i=="dev") { printf "FD\t%s\t%s\n", $(i+1), tolower($1); break } }')
		fi
		[ -n "$_dwp_fdb" ] && printf '%s\n' "$_dwp_fdb"
	} | awk -F'\t' -v mode="$_dwp_mode" '
		$1=="P" {
			pno = $2 + 0
			pname[pno] = $3
			pno_by_name[$3] = pno
			crx[pno] = $4 + 0
			ctx[pno] = $5 + 0
			spd[pno] = $6 + 0
			has_p[pno] = 1
			next
		}
		$1=="F" || $1=="FD" {
			if ($1 == "FD") {
				if (!($2 in pno_by_name)) next
				pno = pno_by_name[$2]
			} else {
				pno = $2 + 0
			}
			mac = $3
			if ((pno in has_p) && !((pno SUBSEP mac) in seen_pm)) {
				seen_pm[pno, mac] = 1
				cnt[pno]++
				only_mac[pno] = mac
				mac_ports[mac]++
			}
			next
		}
		END {
			for (pno in has_p) {
				if (mode == "states") {
					printf "PP\t%s\n", pname[pno]
				}
				if (cnt[pno] == 1) {
					mac = only_mac[pno]
					if (mac_ports[mac] == 1) {
						if (mode == "states") {
							printf "E\t%s\t%s\t%.0f\t%.0f\t%d\n", mac, pname[pno], crx[pno], ctx[pno], spd[pno]
						} else {
							printf "%s\t%s\t%.0f\t%.0f\t%d\n", mac, pname[pno], crx[pno], ctx[pno], spd[pno]
						}
					} else if (mode == "states") {
						printf "M\t%s\t2\n", pname[pno]
					}
				} else if (mode == "states" && cnt[pno] > 1) {
					printf "M\t%s\t%d\n", pname[pno], cnt[pno]
				}
			}
			if (mode == "states") {
				for (pm_k in seen_pm) {
					split(pm_k, parts, SUBSEP)
					printf "PF\t%s\t%s\n", parts[2], pname[parts[1]]
				}
			}
		}
	'
}

# Resolve WAN interface name from table main / probe file (never a vpn).
resolve_wan_dev() {
	_rwd_tuns=${1:-}
	_rwd_all=""
	for _rwd_t in $_rwd_tuns; do
		_rwd_all="$_rwd_all $_rwd_t"
		_rwd_kd=$(vpn_netdev "$_rwd_t" 2>/dev/null || true)
		[ -n "$_rwd_kd" ] && [ "$_rwd_kd" != "$_rwd_t" ] && _rwd_all="$_rwd_all $_rwd_kd"
	done
	_rwd_route=$(ip route show table main 2>/dev/null | awk -v tuns="$_rwd_all " '
		$1=="default" || $1=="0.0.0.0/0" {
			dev=""
			for (i=1;i<=NF;i++) if ($i=="dev") dev=$(i+1)
			if (dev != "" && index(tuns, " " dev " ") == 0) { print dev; exit }
		}')
	_rwd_out=""
	if valid_ifname "$_rwd_route"; then
		case " $_rwd_all " in
			*" $_rwd_route "*) ;;
			*) _rwd_out=$_rwd_route ;;
		esac
	fi
	if [ -z "$_rwd_out" ] && [ -f "$PROBE_FILE" ]; then
		_rwd_probe=$(awk -F= '$1=="wan_dev" && $2!="" { print $2; exit }' "$PROBE_FILE" 2>/dev/null | tr -d '\r')
		if valid_ifname "$_rwd_probe"; then
			case " $_rwd_all " in
				*" $_rwd_probe "*) ;;
				*) _rwd_out=$_rwd_probe ;;
			esac
		fi
	fi
	[ -n "$_rwd_out" ] || _rwd_out=wan
	printf '%s\n' "$_rwd_out"
}

# Read uptime_s and WAN rx/tx byte counters atomically from /proc/uptime + /proc/net/dev (with sysfs fallback).
read_wan_uptime_counters() {
	_rwu_dev=${1:-wan}
	_RWU_UPTIME=""
	_RWU_RX=0
	_RWU_TX=0
	if [ -r /proc/uptime ] && [ -r "${PILOT_PROC_NET_DEV:-/proc/net/dev}" ]; then
		_rwu_res=$(awk -v want="$_rwu_dev" '
			NR==FNR { if (FNR==1 && $1 != "") up = $1; next }
			FNR>2 {
				gsub(/:/, " ", $0)
				if ($1 == want) { rx = $2 + 0; tx = $10 + 0; got = 1 }
			}
			END { printf "%s\t%.0f\t%.0f\t%d\n", up, rx, tx, got }
		' /proc/uptime "${PILOT_PROC_NET_DEV:-/proc/net/dev}" 2>/dev/null)
		_RWU_UPTIME=${_rwu_res%%	*}
		_rwu_rest=${_rwu_res#*	}
		_RWU_RX=${_rwu_rest%%	*}
		_rwu_rest=${_rwu_rest#*	}
		_RWU_TX=${_rwu_rest%%	*}
		_rwu_got=${_rwu_rest#*	}
		if [ "${_rwu_got:-0}" -ne 1 ] && [ -d "/sys/class/net/$_rwu_dev" ]; then
			_RWU_RX=$(cat "/sys/class/net/$_rwu_dev/statistics/rx_bytes" 2>/dev/null || echo 0)
			_RWU_TX=$(cat "/sys/class/net/$_rwu_dev/statistics/tx_bytes" 2>/dev/null || echo 0)
		fi
	else
		_RWU_UPTIME=$(cut -d' ' -f1 /proc/uptime 2>/dev/null || echo "")
		if [ -d "/sys/class/net/$_rwu_dev" ]; then
			_RWU_RX=$(cat "/sys/class/net/$_rwu_dev/statistics/rx_bytes" 2>/dev/null || echo 0)
			_RWU_TX=$(cat "/sys/class/net/$_rwu_dev/statistics/tx_bytes" 2>/dev/null || echo 0)
		fi
	fi
	case "$_RWU_RX" in ""|*[!0-9]*) _RWU_RX=0 ;; esac
	case "$_RWU_TX" in ""|*[!0-9]*) _RWU_TX=0 ;; esac
}

# Read uptime_s and interface rx/tx lines from /proc/uptime + /proc/net/dev (with sysfs fallback).
read_stats_ifaces() {
	_rsi_want=${1:-wan}
	_rsi_wan=${2:-wan}
	_RSI_UPTIME=""
	_RSI_WAN_RX=0
	_RSI_WAN_TX=0
	_RSI_OUT=""
	_rsi_seen=""
	if [ -r /proc/uptime ] && [ -r "${PILOT_PROC_NET_DEV:-/proc/net/dev}" ]; then
		_rsi_res=$(awk -v want=" $_rsi_want " -v wan="$_rsi_wan" '
			NR==FNR { if (FNR==1 && $1 != "") up = $1; next }
			FNR>2 {
				gsub(/:/, " ", $0)
				dev = $1
				if (index(want, " " dev " ") > 0) {
					r = $2 + 0; t = $10 + 0
					seen = (seen == "" ? dev : seen " " dev)
					if (dev == wan) { wr = r; wt = t }
					lines = (lines == "" ? "" : lines "\n") sprintf("if_%s_rx=%.0f\nif_%s_tx=%.0f", dev, r, dev, t)
				}
			}
			END { printf "%s|%.0f|%.0f|%s|%s\n", up, wr+0, wt+0, seen, lines }
		' /proc/uptime "${PILOT_PROC_NET_DEV:-/proc/net/dev}" 2>/dev/null)
		_RSI_UPTIME=${_rsi_res%%|*}
		_rsi_rest=${_rsi_res#*|}
		_RSI_WAN_RX=${_rsi_rest%%|*}
		_rsi_rest=${_rsi_rest#*|}
		_RSI_WAN_TX=${_rsi_rest%%|*}
		_rsi_rest=${_rsi_rest#*|}
		_rsi_seen=${_rsi_rest%%|*}
		_RSI_OUT=${_rsi_rest#*|}
	elif [ -r /proc/uptime ]; then
		read -r _RSI_UPTIME _ < /proc/uptime 2>/dev/null || _RSI_UPTIME=""
	fi
	for _rsi_i in $_rsi_want; do
		case " $_rsi_seen " in *" $_rsi_i "*) continue ;; esac
		[ -d "/sys/class/net/$_rsi_i" ] || continue
		_srx=0; _stx=0
		read -r _srx < "/sys/class/net/$_rsi_i/statistics/rx_bytes" 2>/dev/null || _srx=0
		read -r _stx < "/sys/class/net/$_rsi_i/statistics/tx_bytes" 2>/dev/null || _stx=0
		_RSI_OUT="${_RSI_OUT:+${_RSI_OUT}
}if_${_rsi_i}_rx=${_srx}
if_${_rsi_i}_tx=${_stx}"
		if [ "$_rsi_i" = "$_rsi_wan" ]; then
			_RSI_WAN_RX=$_srx
			_RSI_WAN_TX=$_stx
		fi
	done
	case "$_RSI_WAN_RX" in ""|*[!0-9]*) _RSI_WAN_RX=0 ;; esac
	case "$_RSI_WAN_TX" in ""|*[!0-9]*) _RSI_WAN_TX=0 ;; esac
}

# Acquire mkdir lock when flock is absent ($1: fast=1 waits <=0.5s, 0 waits <=8s).
usage_lock_acquire_mkdir() {
	_ul_fast=${1:-0}
	_ul_dir=/tmp/pilot-client-usage.lock
	_ul_i=0
	_ul_max=8
	[ "$_ul_fast" = "1" ] && _ul_max=5
	while [ "$_ul_i" -lt "$_ul_max" ]; do
		if mkdir "$_ul_dir" 2>/dev/null; then
			echo "$$" > "$_ul_dir/pid" 2>/dev/null || true
			return 0
		fi
		_ul_now=$(date +%s)
		_ul_then=$(date -r "$_ul_dir" +%s 2>/dev/null || echo "$_ul_now")
		if [ $((_ul_now - _ul_then)) -gt 20 ]; then
			rm -rf "$_ul_dir" 2>/dev/null || true
		fi
		_ul_i=$((_ul_i + 1))
		if [ "$_ul_fast" = "1" ]; then
			sleep 0.1 2>/dev/null || break
		else
			sleep 1
		fi
	done
	return 1
}

usage_lock_release_mkdir() {
	_ul_dir=/tmp/pilot-client-usage.lock
	_ul_owner=$(cat "$_ul_dir/pid" 2>/dev/null || true)
	if [ -z "$_ul_owner" ] || [ "$_ul_owner" = "$$" ]; then
		rm -rf "$_ul_dir" 2>/dev/null || true
	fi
}

# Read-only platform & offload detection (60s cache in /tmp/pilot-usage-plat.cache; nft list flowtables only in usage mode).
usage_detect_platform() {
	_ud_wan=${1:-wan}
	_ud_tuns=${2:-}
	_ud_mode=${3:-usage}
	_ud_now=${4:-$(date +%s 2>/dev/null || echo 0)}
	_ud_fw_conf=${PILOT_FIREWALL_CONF:-/etc/config/firewall}
	_ud_fw_mtime=0
	[ -e "$_ud_fw_conf" ] && _ud_fw_mtime=$(date -r "$_ud_fw_conf" +%s 2>/dev/null || echo 0)
	_ud_esig="${PILOT_KERNEL_RELEASE:-}~${PILOT_SFE_ACTIVE:-}~${PILOT_IS_MTK:-}~${PILOT_MTK_PPE:-}~${PILOT_MTK_WED:-}~${PILOT_NSS_OFFLOAD:-}~${PILOT_ECM_ACTIVE:-}~${PILOT_CT_ACCT_FILE:-}~${PILOT_CONNTRACK_FILE:-}~${PILOT_NF_CONNTRACK:-}~${PILOT_SYS_MODULE:-}~${PILOT_PROC_MODULES:-}~${PILOT_FIREWALL_CONF:-}~${PILOT_BOARD_NAME:-}~${PILOT_NFT_FLOWTABLES:-}"

	_ud_plat_cache=/tmp/pilot-usage-plat.cache
	if [ -s "$_ud_plat_cache" ]; then
		IFS='|' read -r _up_ts _up_ft_scanned _up_wan _up_tuns _up_fwm _up_esig _UD_FT_HW _UD_FT_LAN_DEVS _UD_FO _UD_FO_HW _UD_EGRESS_OK _UD_ECM _UD_WIFI_NSS _UD_MTK_WED _UD_MTK_PPE _UD_IS_MTK _UD_SFE _UD_HW_OFFLOAD _UD_SW_OFFLOAD _UD_CT_ACCT _UD_CT_AVAIL < "$_ud_plat_cache" 2>/dev/null || _up_ts=""
		case "$_up_ts" in
			""|*[!0-9]*) ;;
			*)
				if [ "$_up_wan" = "$_ud_wan" ] && [ "$_up_tuns" = "$_ud_tuns" ] && [ "$_up_fwm" = "$_ud_fw_mtime" ] && [ "$_up_esig" = "$_ud_esig" ]; then
					_up_age=$((_ud_now - _up_ts))
					if [ "$_up_age" -ge 0 ] && [ "$_up_age" -lt 60 ] && { [ "$_ud_mode" != "usage" ] || [ "${_up_ft_scanned:-0}" = "1" ]; }; then
						return 0
					fi
				fi
				;;
		esac
	fi

	_UD_FO=0
	_UD_FO_HW=0
	if [ -s "$_ud_fw_conf" ]; then
		_ud_fo_pair=$(awk '
			/^[ \t]*config[ \t]+defaults\b/ { in_def=1; next }
			/^[ \t]*config[ \t]+/ { in_def=0 }
			in_def {
				if ($1 == "option" && $2 == "flow_offloading") {
					v=$3; gsub(/['\''"]/, "", v); fo=v
				} else if ($1 == "option" && $2 == "flow_offloading_hw") {
					v=$3; gsub(/['\''"]/, "", v); fohw=v
				}
			}
			END { printf "%d|%d\n", fo+0, fohw+0 }
		' "$_ud_fw_conf" 2>/dev/null)
		_UD_FO=${_ud_fo_pair%%|*}
		_UD_FO_HW=${_ud_fo_pair#*|}
	else
		_ud_fo_cache=/tmp/pilot-usage-fo.cache
		_ud_use_cache=0
		if [ "$_ud_mode" != "usage" ] && [ -s "$_ud_fo_cache" ]; then
			read -r _ud_fc_ts _ud_fc_fo _ud_fc_fohw < "$_ud_fo_cache" 2>/dev/null || true
			case "$_ud_fc_ts" in
				*[!0-9]*|"") ;;
				*)
					if [ $((_ud_now - _ud_fc_ts)) -ge 0 ] && [ $((_ud_now - _ud_fc_ts)) -lt 60 ]; then
						_UD_FO=${_ud_fc_fo:-0}
						_UD_FO_HW=${_ud_fc_fohw:-0}
						_ud_use_cache=1
					fi
					;;
			esac
		fi
		if [ "$_ud_use_cache" != "1" ]; then
			_UD_FO=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo 0)
			_UD_FO_HW=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo 0)
			printf '%s %s %s\n' "$_ud_now" "$_UD_FO" "$_UD_FO_HW" > "${_ud_fo_cache}.tmp.$$" 2>/dev/null && mv -f "${_ud_fo_cache}.tmp.$$" "$_ud_fo_cache" 2>/dev/null || true
		fi
	fi

	_UD_FT_HW=0
	_UD_FT_LAN_DEVS=""
	_ud_ft_cache=/tmp/pilot-usage-ft.cache
	_ud_ft_hit=0
	_ud_ft_scanned=0
	if [ -s "$_ud_ft_cache" ]; then
		IFS='|' read -r _uf_ts _uf_hw _uf_devs _uf_esig < "$_ud_ft_cache" 2>/dev/null || _uf_ts=""
		if [ "$_uf_esig" = "$_ud_esig" ]; then
			case "$_uf_ts" in
				""|*[!0-9]*) ;;
				*)
					_uf_age=$((_ud_now - _uf_ts))
					if [ "$_ud_mode" != "usage" ] || { [ "$_uf_age" -ge 0 ] && [ "$_uf_age" -lt 60 ]; }; then
						_UD_FT_HW=${_uf_hw:-0}
						_UD_FT_LAN_DEVS=${_uf_devs:-}
						_ud_ft_hit=1
						_ud_ft_scanned=1
					fi
					;;
			esac
		fi
	fi
	if [ "$_ud_ft_hit" != "1" ] && [ "$_ud_mode" = "usage" ]; then
		_ud_ft_scanned=1
		_ud_ft=$(nft list flowtables 2>/dev/null || true)
		if [ -n "$_ud_ft" ]; then
			_ud_ft_info=$(printf '%s\n' "$_ud_ft" | awk -v wan="$_ud_wan" -v tuns=" $_ud_tuns " '
				/flags[ \t]+offload/ { hw = 1 }
				/devices[ \t]*=/ { in_d = 1 }
				in_d {
					line = $0
					sub(/^.*devices[ \t]*=[ \t]*/, "", line)
					gsub(/[{}"'\'',]/, " ", line)
					n = split(line, a, /[ \t]+/)
					for (i = 1; i <= n; i++) {
						d = a[i]
						if (d == "" || d == "wan" || d == wan || d == "lo") continue
						if (d ~ /^(pppoe-|awg|wg|tun|tap|wan\.)/) continue
						if (wan != "" && index(d, wan ".") == 1) continue
						if (index(tuns, " " d " ") > 0) continue
						if (!(d in seen)) { seen[d] = 1; devs = (devs == "" ? d : devs " " d) }
					}
					if ($0 ~ /\}/) in_d = 0
				}
				END { printf "%d|%s\n", hw + 0, devs }
			')
			_UD_FT_HW=${_ud_ft_info%%|*}
			_UD_FT_LAN_DEVS=${_ud_ft_info#*|}
		fi
		printf '%s|%s|%s|%s\n' "$_ud_now" "$_UD_FT_HW" "$_UD_FT_LAN_DEVS" "$_ud_esig" > "${_ud_ft_cache}.tmp.$$" 2>/dev/null && mv -f "${_ud_ft_cache}.tmp.$$" "$_ud_ft_cache" 2>/dev/null || rm -f "${_ud_ft_cache}.tmp.$$"
	fi

	_ud_krel=${PILOT_KERNEL_RELEASE:-$(uname -r 2>/dev/null || echo 6.1)}
	_UD_EGRESS_OK=$(printf '%s\n' "$_ud_krel" | awk -F. '{ maj=$1+0; min=$2+0; print ((maj > 5) || (maj == 5 && min >= 16)) ? 1 : 0 }')

	_ud_sysmod=${PILOT_SYS_MODULE:-/sys/module}
	_ud_mods=${PILOT_PROC_MODULES:-/proc/modules}
	_UD_ECM=0
	if [ "${PILOT_ECM_ACTIVE:-0}" = "1" ] || [ -d "$_ud_sysmod/qca_nss_ecm" ] || [ -d "$_ud_sysmod/ecm" ]; then
		_UD_ECM=1
	elif [ -r "$_ud_mods" ] && grep -qE '^(qca_nss_ecm|ecm) ' "$_ud_mods" 2>/dev/null; then
		_UD_ECM=1
	fi

	_UD_WIFI_NSS=0
	if [ -n "${PILOT_NSS_OFFLOAD:-}" ]; then
		_ud_nv=0
		[ -r "$PILOT_NSS_OFFLOAD" ] && read -r _ud_nv < "$PILOT_NSS_OFFLOAD" 2>/dev/null || _ud_nv=0
		case "$_ud_nv" in 1|Y|y) _UD_WIFI_NSS=1 ;; esac
	else
		for _ud_f in "$_ud_sysmod/ath11k/parameters/nss_offload" "$_ud_sysmod/ath12k/parameters/nss_offload"; do
			[ -r "$_ud_f" ] || continue
			read -r _ud_nv < "$_ud_f" 2>/dev/null || _ud_nv=0
			case "$_ud_nv" in 1|Y|y) _UD_WIFI_NSS=1; break ;; esac
		done
	fi

	_UD_MTK_WED=0
	if [ -n "${PILOT_MTK_WED:-}" ]; then
		_ud_wv=0
		[ -r "$PILOT_MTK_WED" ] && read -r _ud_wv < "$PILOT_MTK_WED" 2>/dev/null || _ud_wv=0
		case "$_ud_wv" in 1|Y|y) _UD_MTK_WED=1 ;; esac
	else
		for _ud_f in "$_ud_sysmod/mt7915e/parameters/wed_enable" "$_ud_sysmod/mt7996e/parameters/wed_enable"; do
			[ -r "$_ud_f" ] || continue
			read -r _ud_wv < "$_ud_f" 2>/dev/null || _ud_wv=0
			case "$_ud_wv" in 1|Y|y) _UD_MTK_WED=1; break ;; esac
		done
	fi

	_UD_MTK_PPE=0
	if [ "${PILOT_MTK_PPE:-0}" = "1" ] || [ -d "$_ud_sysmod/mtk_ppe" ]; then
		_UD_MTK_PPE=1
	elif [ -r "$_ud_mods" ] && grep -q '^mtk_ppe ' "$_ud_mods" 2>/dev/null; then
		_UD_MTK_PPE=1
	fi
	_ud_board=""
	[ -r "${PILOT_BOARD_NAME:-/tmp/sysinfo/board_name}" ] && read -r _ud_board < "${PILOT_BOARD_NAME:-/tmp/sysinfo/board_name}" 2>/dev/null || _ud_board=""
	_UD_IS_MTK=0
	if [ "${PILOT_IS_MTK:-0}" = "1" ] || [ "$_UD_MTK_PPE" = "1" ] || [ "$_UD_MTK_WED" = "1" ]; then
		_UD_IS_MTK=1
	elif printf '%s\n' "$_ud_board" | grep -qiE 'mediatek|mt79|filogic'; then
		_UD_IS_MTK=1
		[ "$_UD_FO_HW" = "1" ] || [ "$_UD_FT_HW" = "1" ] && _UD_MTK_PPE=1
	fi

	_UD_SFE=0
	if [ "${PILOT_SFE_ACTIVE:-0}" = "1" ] || [ -d "$_ud_sysmod/shortcut_fe" ] || [ -d "$_ud_sysmod/fast_classifier" ] || [ -d "$_ud_sysmod/shortcut_fe_cm" ]; then
		_UD_SFE=1
	elif [ -r "$_ud_mods" ] && grep -qE '^(shortcut_fe|fast_classifier|shortcut_fe_cm) ' "$_ud_mods" 2>/dev/null; then
		_UD_SFE=1
	fi

	_UD_HW_OFFLOAD=0
	case "$_UD_FO_HW:$_UD_FT_HW:$_UD_ECM:$_UD_MTK_PPE:$_UD_MTK_WED" in *1*) _UD_HW_OFFLOAD=1 ;; esac
	_UD_SW_OFFLOAD=0
	[ "$_UD_FO" = "1" ] && _UD_SW_OFFLOAD=1

	_UD_CT_ACCT=0
	[ -r "${PILOT_CT_ACCT_FILE:-/proc/sys/net/netfilter/nf_conntrack_acct}" ] && read -r _UD_CT_ACCT < "${PILOT_CT_ACCT_FILE:-/proc/sys/net/netfilter/nf_conntrack_acct}" 2>/dev/null || _UD_CT_ACCT=0
	case "$_UD_CT_ACCT" in 1) ;; *) _UD_CT_ACCT=0 ;; esac
	_UD_CT_AVAIL=0
	if [ "$_UD_CT_ACCT" = "1" ]; then
		if [ -r "${PILOT_CONNTRACK_FILE:-}" ]; then
			_UD_CT_AVAIL=1
		elif [ -r "${PILOT_NF_CONNTRACK:-/proc/net/nf_conntrack}" ] || command -v conntrack >/dev/null 2>&1; then
			_UD_CT_AVAIL=1
		fi
	fi

	printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
		"$_ud_now" "$_ud_ft_scanned" "$_ud_wan" "$_ud_tuns" "$_ud_fw_mtime" "$_ud_esig" \
		"$_UD_FT_HW" "$_UD_FT_LAN_DEVS" "$_UD_FO" "$_UD_FO_HW" "$_UD_EGRESS_OK" \
		"$_UD_ECM" "$_UD_WIFI_NSS" "$_UD_MTK_WED" "$_UD_MTK_PPE" "$_UD_IS_MTK" \
		"$_UD_SFE" "$_UD_HW_OFFLOAD" "$_UD_SW_OFFLOAD" "$_UD_CT_ACCT" "$_UD_CT_AVAIL" \
		> "${_ud_plat_cache}.tmp.$$" 2>/dev/null && mv -f "${_ud_plat_cache}.tmp.$$" "$_ud_plat_cache" 2>/dev/null || rm -f "${_ud_plat_cache}.tmp.$$"
}

# Build/rebuild netdev pilot_usage hooks ONLY in usage mode (<=1 per 300s), cache nft list 60s,
# and read solely from /tmp/pilot-usage-nft.cache in stats/rates/cron_ram.
usage_collect_netdev() {
	_ucn_mode=${1:-stats}
	_ucn_mac_list=${2:-}
	_ucn_now=${3:-$(date +%s 2>/dev/null || echo 0)}
	_UCN_REBASED=0
	_UCN_EGRESS_FAIL=0
	_UCN_FROM_CACHE=0
	_UCN_TARGET_DEVS=${_UD_FT_LAN_DEVS:-br-lan}
	[ -n "$_UCN_TARGET_DEVS" ] || _UCN_TARGET_DEVS=br-lan

	_ucn_cache_f=/tmp/pilot-usage-nft.cache
	_ucn_esig="${USAGE_TABLE:-}~${USAGE_NFT_UP:-}~${USAGE_NFT_DN:-}~${PILOT_NFT_STATEFUL:-}~${_UCN_TARGET_DEVS}"

	if [ "$_ucn_mode" != "usage" ]; then
		_UCN_FROM_CACHE=1
		if [ -s "$_ucn_cache_f" ]; then
			awk '/^N\t/ { print }' "$_ucn_cache_f"
		fi
		return 0
	fi

	_ucn_dev_sig=""
	_ucn_sorted_devs=$(printf '%s\n' $_UCN_TARGET_DEVS | sort -u)
	for _ucn_d in $_ucn_sorted_devs; do
		_ucn_idx=$(cat "/sys/class/net/$_ucn_d/ifindex" 2>/dev/null || echo 0)
		_ucn_dev_sig="${_ucn_dev_sig:+${_ucn_dev_sig},}${_ucn_d}:${_ucn_idx}"
	done

	_ucn_sync_f=/tmp/pilot-usage-nft-sync-at
	_ucn_sync_ts=0
	if [ -s "$_ucn_sync_f" ]; then
		read -r _ucn_sync_ts < "$_ucn_sync_f" 2>/dev/null || _ucn_sync_ts=0
		case "$_ucn_sync_ts" in *[!0-9]*|"") _ucn_sync_ts=0 ;; esac
	fi
	_ucn_sync_due=0
	if [ "$_ucn_sync_ts" = "0" ] || [ $((_ucn_now - _ucn_sync_ts)) -ge 300 ] || [ "$_ucn_now" -lt "$_ucn_sync_ts" ]; then
		_ucn_sync_due=1
	fi

	if [ "$_ucn_sync_due" = "0" ] && [ -s "$_ucn_cache_f" ]; then
		read -r _ucn_chdr < "$_ucn_cache_f" 2>/dev/null || _ucn_chdr=""
		case "$_ucn_chdr" in
			"#nft "*)
				_ucn_crest=${_ucn_chdr#\#nft }
				_ucn_cts=${_ucn_crest%%|*}
				_ucn_cesig=${_ucn_crest#*|}
				case "$_ucn_cts" in
					""|*[!0-9]*) ;;
					*)
						if [ "$_ucn_cesig" = "$_ucn_esig" ] && [ $((_ucn_now - _ucn_cts)) -ge 0 ] && [ $((_ucn_now - _ucn_cts)) -lt 60 ]; then
							_UCN_FROM_CACHE=1
							awk '/^N\t/ { print }' "$_ucn_cache_f"
							return 0
						fi
						;;
				esac
				;;
		esac
	fi

	_ucn_tbl_ok=0
	nft list table netdev pilot_usage >/dev/null 2>&1 && _ucn_tbl_ok=1
	if [ "$_ucn_sync_due" != "1" ] && [ "$_ucn_tbl_ok" != "1" ]; then
		return 0
	fi

	_ucn_devs_file=/tmp/pilot-usage-devs
	_ucn_prev_sig=$(cat "$_ucn_devs_file" 2>/dev/null || true)
	_ucn_need_rebuild=0
	if [ "$_ucn_sync_due" = "1" ]; then
		if [ "$_ucn_tbl_ok" != "1" ]; then
			_ucn_need_rebuild=1
		elif [ -n "$_ucn_prev_sig" ] && [ "$_ucn_prev_sig" != "$_ucn_dev_sig" ]; then
			_ucn_need_rebuild=1
		elif [ -z "$_ucn_prev_sig" ] && [ "$_UCN_TARGET_DEVS" != "br-lan" ]; then
			_ucn_need_rebuild=1
		fi
	fi

	if [ "$_ucn_need_rebuild" = "1" ]; then
		nft delete table netdev pilot_usage 2>/dev/null || true
		if ! nft add table netdev pilot_usage 2>/dev/null; then
			_UCN_EGRESS_FAIL=1
			return 1
		fi
		_ucn_ci=0
		for _ucn_d in $_ucn_sorted_devs; do
			if [ "$_UCN_TARGET_DEVS" = "br-lan" ]; then
				_ucn_cu="up"; _ucn_cd="down"
			else
				_ucn_cu="up_${_ucn_ci}"; _ucn_cd="down_${_ucn_ci}"
			fi
			if ! nft add chain netdev pilot_usage "$_ucn_cu" "{ type filter hook ingress device \"$_ucn_d\" priority -160; policy accept; }" 2>/dev/null; then
				nft delete table netdev pilot_usage 2>/dev/null || true
				rm -f "$_ucn_devs_file" 2>/dev/null || true
				_UCN_EGRESS_FAIL=1
				return 1
			fi
			if ! nft add chain netdev pilot_usage "$_ucn_cd" "{ type filter hook egress device \"$_ucn_d\" priority -160; policy accept; }" 2>/dev/null; then
				nft delete table netdev pilot_usage 2>/dev/null || true
				rm -f "$_ucn_devs_file" 2>/dev/null || true
				_UCN_EGRESS_FAIL=1
				return 1
			fi
			_ucn_ci=$((_ucn_ci + 1))
		done
		printf '%s\n' "$_ucn_dev_sig" > "$_ucn_devs_file" 2>/dev/null || true
		_UCN_REBASED=1
	elif [ "$_ucn_sync_due" = "1" ] && [ -z "$_ucn_prev_sig" ]; then
		printf '%s\n' "$_ucn_dev_sig" > "$_ucn_devs_file" 2>/dev/null || true
	fi

	_ucn_raw=/tmp/pilot-client-usage-nftraw.$$
	if [ "$_UCN_TARGET_DEVS" = "br-lan" ]; then
		{
			echo "chain up {"
			nft list chain netdev pilot_usage up 2>/dev/null
			echo "}"
			echo "chain down {"
			nft list chain netdev pilot_usage down 2>/dev/null
			echo "}"
		} > "$_ucn_raw"
	else
		nft list table netdev pilot_usage 2>/dev/null > "$_ucn_raw"
	fi

	if [ "$_ucn_sync_due" = "1" ]; then
		printf '%s\n' "$_ucn_now" > "${_ucn_sync_f}.tmp.$$" 2>/dev/null && mv -f "${_ucn_sync_f}.tmp.$$" "$_ucn_sync_f" 2>/dev/null || rm -f "${_ucn_sync_f}.tmp.$$"
		if [ -n "$_ucn_mac_list" ]; then
			# Compute missing rules in one awk pass instead of 2*N tr|grep subshells.
			_ucn_missing=$(awk -v macs="$_ucn_mac_list" '
				/ether[ \t]+saddr/ {
					for (i = 1; i <= NF; i++) if ($i == "saddr") have_up[tolower($(i + 1))] = 1
				}
				/ether[ \t]+daddr/ {
					for (i = 1; i <= NF; i++) if ($i == "daddr") have_dn[tolower($(i + 1))] = 1
				}
				END {
					n = split(macs, ml, /[ \t\n]+/)
					for (i = 1; i <= n; i++) {
						m = tolower(ml[i])
						if (m == "" || m ~ /[^0-9a-f:]/) continue
						if (!(m in have_up)) printf "u\t%s\n", m
						if (!(m in have_dn)) printf "d\t%s\n", m
					}
				}
			' "$_ucn_raw")
			if [ -n "$_ucn_missing" ]; then
				_ucn_added=0
				_ucn_ci=0
				for _ucn_d in $_ucn_sorted_devs; do
					if [ "$_UCN_TARGET_DEVS" = "br-lan" ]; then
						_ucn_cu="up"; _ucn_cd="down"
					else
						_ucn_cu="up_${_ucn_ci}"; _ucn_cd="down_${_ucn_ci}"
					fi
					while IFS='	' read -r _ucn_dir _ucn_m; do
						[ -n "$_ucn_m" ] || continue
						if [ "$_ucn_dir" = "u" ]; then
							nft add rule netdev pilot_usage "$_ucn_cu" ether saddr "$_ucn_m" counter comment \"vol\" 2>/dev/null && _ucn_added=1
						elif [ "$_ucn_dir" = "d" ]; then
							nft add rule netdev pilot_usage "$_ucn_cd" ether daddr "$_ucn_m" counter comment \"vol\" 2>/dev/null && _ucn_added=1
						fi
					done <<EOF
$_ucn_missing
EOF
					_ucn_ci=$((_ucn_ci + 1))
				done
				if [ "$_ucn_added" -eq 1 ]; then
					if [ "$_UCN_TARGET_DEVS" = "br-lan" ]; then
						{
							echo "chain up {"
							nft list chain netdev pilot_usage up 2>/dev/null
							echo "}"
							echo "chain down {"
							nft list chain netdev pilot_usage down 2>/dev/null
							echo "}"
						} > "$_ucn_raw"
					else
						nft list table netdev pilot_usage 2>/dev/null > "$_ucn_raw"
					fi
				fi
			fi
		fi
	fi

	_ucn_parsed=$(awk '
		/chain up/ { dir = "up"; next }
		/chain down/ { dir = "dn"; next }
		/comment "vol"/ {
			m = ""; b = 0
			for (i = 1; i <= NF; i++) {
				if (dir == "up" && $i == "saddr") m = tolower($(i + 1))
				if (dir == "dn" && $i == "daddr") m = tolower($(i + 1))
				if ($i == "bytes") b = $(i + 1) + 0
			}
			if (m != "") {
				seen[m] = 1
				if (dir == "dn") dn[m] += b
				else if (dir == "up") up[m] += b
			}
		}
		END {
			for (m in seen) printf "N\t%s\t%.0f\t%.0f\n", m, dn[m] + 0, up[m] + 0
		}
	' "$_ucn_raw")
	rm -f "$_ucn_raw"
	{
		printf '#nft %s|%s\n' "$_ucn_now" "$_ucn_esig"
		[ -n "$_ucn_parsed" ] && printf '%s\n' "$_ucn_parsed"
	} > "${_ucn_cache_f}.tmp.$$" 2>/dev/null && mv -f "${_ucn_cache_f}.tmp.$$" "$_ucn_cache_f" 2>/dev/null || rm -f "${_ucn_cache_f}.tmp.$$"
	[ -n "$_ucn_parsed" ] && printf '%s\n' "$_ucn_parsed"
	return 0
}

# Collect conntrack byte deltas per MAC (IPv4 + IPv6 via neigh, SNAT + DNAT,
# MediaTek 2^32 outlier filter, and 120s flow cache against /proc bucket skips).
usage_collect_conntrack() {
	_ucc_cur=${1}
	_ucc_dt=${2:-0}
	_ucc_now=${3:-0}
	_ucc_mtk=${4:-0}
	_ucc_ct_cache=/tmp/pilot-usage-ct
	_ucc_ram=/tmp/pilot-usage-ram
	_ucc_dump=/tmp/pilot-usage-ctdump.$$
	_ucc_rm_dump=0

	if [ -n "${PILOT_CONNTRACK_FILE:-}" ] && [ -r "$PILOT_CONNTRACK_FILE" ]; then
		_ucc_dump=$PILOT_CONNTRACK_FILE
	elif command -v conntrack >/dev/null 2>&1; then
		conntrack -L -o id 2>/dev/null > "$_ucc_dump"
		_ucc_rm_dump=1
		if [ ! -s "$_ucc_dump" ] && [ -r "${PILOT_NF_CONNTRACK:-/proc/net/nf_conntrack}" ]; then
			_ucc_dump=${PILOT_NF_CONNTRACK:-/proc/net/nf_conntrack}
			rm -f "/tmp/pilot-usage-ctdump.$$"
			_ucc_rm_dump=0
		fi
	elif [ -r "${PILOT_NF_CONNTRACK:-/proc/net/nf_conntrack}" ]; then
		_ucc_dump=${PILOT_NF_CONNTRACK:-/proc/net/nf_conntrack}
	else
		: > "$_ucc_dump"
		_ucc_rm_dump=1
	fi

	{
		ip -o addr show dev br-lan 2>/dev/null || true
		ip -6 neigh show dev br-lan 2>/dev/null || true
	} | awk -v dt="$_ucc_dt" -v now="$_ucc_now" -v is_mtk="$_ucc_mtk" \
	    -v ct_cache="$_ucc_ct_cache" -v next_cache="${_ucc_ct_cache}.tmp.$$" \
	    -v ram_f="$_ucc_ram" -v cur_f="$_ucc_cur" -v dump_f="$_ucc_dump" '
		function is_multicast_or_ll(addr) {
			if (addr == "" || addr ~ /^(22[4-9]|23[0-9]|255\.|127\.)/) return 1
			if (addr ~ /^(fe80:|ff|::1$)/) return 1
			return 0
		}
		function max_flow_cap(mac,   mbps, eff_dt) {
			mbps = (mac in link_mbps && link_mbps[mac] > 0) ? link_mbps[mac] : 2500
			eff_dt = (dt >= 1) ? dt : 5
			return mbps * 125000 * eff_dt * 1.25
		}
		function outlier_reject(d, prev_v, mac,   cap) {
			if (d <= 0) return 0
			cap = max_flow_cap(mac)
			if (d > cap) return 1
			if (is_mtk + 0 == 1 && prev_v > 0 && d >= 4290000000 && dt <= 60) return 1
			return 0
		}
		BEGIN {
			while ((getline line < cur_f) > 0) {
				split(line, a, "\t")
				if ((a[1] == "L" || a[1] == "A") && a[2] != "" && a[3] != "") {
					ipk = tolower(a[3])
					if (!(ipk in ip2mac)) ip2mac[ipk] = tolower(a[2])
				} else if (a[1] == "W") {
					s = a[5] + 0; if (s > link_mbps[a[2]]) link_mbps[a[2]] = s
				} else if (a[1] == "E") {
					s = a[6] + 0; if (s > link_mbps[a[2]]) link_mbps[a[2]] = s
				}
			}
			close(cur_f)
			has_ct_prev = 0
			while ((getline line < ct_cache) > 0) {
				if (line ~ /^#/) { has_ct_prev = 1; continue }
				n = split(line, a, "\t")
				if (n >= 4 && a[1] != "") {
					has_ct_prev = 1
					prev_o[a[1]] = a[2] + 0
					prev_r[a[1]] = a[3] + 0
					prev_ts[a[1]] = a[4] + 0
				}
			}
			close(ct_cache)
			while ((getline line < ram_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 12 && a[1] != "") {
					cum_rx[a[1]] = a[11] + 0
					cum_tx[a[1]] = a[12] + 0
				}
			}
			close(ram_f)
		}
		{
			if ($1 ~ /^[0-9]+:$/ && ($3 == "inet" || $3 == "inet6")) {
				rip = tolower($4); sub(/\/.*$/, "", rip)
				if (rip != "") router_ip[rip] = 1
			} else {
				ip = tolower($1)
				if (ip !~ /^(fe80:|ff)/) {
					for (i = 2; i < NF; i++) {
						if ($i == "lladdr" && $(i + 1) ~ /^[0-9a-fA-F:]{17}$/) {
							if (!(ip in ip2mac)) ip2mac[ip] = tolower($(i + 1))
							break
						}
					}
				}
			}
		}
		END {
			while ((getline line < dump_f) > 0) {
				n = split(line, tok_a, /[ \t]+/)
				if (n < 6) continue
				fam = (tok_a[1] == "ipv4" || tok_a[1] == "ipv6") ? tok_a[1] : "ip"
				proto = ""
				for (i = 1; i <= 5 && i <= n; i++) {
					if (tok_a[i] == "tcp" || tok_a[i] == "udp" || tok_a[i] == "icmp" || tok_a[i] == "icmpv6" || tok_a[i] == "gre") { proto = tok_a[i]; break }
				}
				if (proto == "") proto = tok_a[1]
				o_src = ""; o_dst = ""; o_sp = ""; o_dp = ""; o_b = -1
				r_src = ""; r_dst = ""; r_sp = ""; r_dp = ""; r_b = -1
				fid = ""; t = 0
				for (i = 1; i <= n; i++) {
					tok = tok_a[i]
					if (tok ~ /^src=/) {
						t++; v = tolower(substr(tok, 5))
						if (t == 1) o_src = v; else if (t == 2) r_src = v
					} else if (tok ~ /^dst=/) {
						v = tolower(substr(tok, 5))
						if (t == 1) o_dst = v; else if (t == 2) r_dst = v
					} else if (tok ~ /^sport=/) {
						v = substr(tok, 7)
						if (t == 1) o_sp = v; else if (t == 2) r_sp = v
					} else if (tok ~ /^dport=/) {
						v = substr(tok, 7)
						if (t == 1) o_dp = v; else if (t == 2) r_dp = v
					} else if (tok ~ /^bytes=/) {
						v = substr(tok, 7) + 0
						if (t == 1) o_b = v; else if (t == 2) r_b = v
					} else if (tok ~ /^id=/) {
						fid = substr(tok, 4)
					}
				}
				if (t < 2 || o_b < 0 || r_b < 0) continue
				if (is_multicast_or_ll(o_src) || is_multicast_or_ll(o_dst)) continue
				o_is_local = ((o_src in ip2mac) || (o_src in router_ip))
				d_is_local = ((o_dst in ip2mac) || (o_dst in router_ip))
				if (o_is_local && d_is_local) continue

				mac = ""; dir = 0
				if ((o_src in ip2mac) && !d_is_local) {
					mac = ip2mac[o_src]; dir = 1
				} else if (!o_is_local && (r_src in ip2mac)) {
					mac = ip2mac[r_src]; dir = 2
				}
				if (mac == "") continue

				fkey = (fid != "") ? (fid ":" proto ":" o_src ":" o_sp ":" o_dp) : (fam ":" proto ":" o_src ":" o_dst ":" o_sp ":" o_dp ":" r_src ":" r_dst ":" r_sp ":" r_dp)
				seen_flow[fkey] = 1
				cur_o[fkey] = o_b; cur_r[fkey] = r_b

				if (fkey in prev_o) {
					d_o = (o_b >= prev_o[fkey]) ? (o_b - prev_o[fkey]) : 0
					d_r = (r_b >= prev_r[fkey]) ? (r_b - prev_r[fkey]) : 0
					po = prev_o[fkey]; pr = prev_r[fkey]
				} else if (has_ct_prev) {
					d_o = o_b; d_r = r_b; po = 0; pr = 0
				} else {
					# Cold start of CT cache: baseline pre-existing flows with 0 delta.
					d_o = 0; d_r = 0; po = 0; pr = 0
				}
				if (outlier_reject(d_o, po, mac)) d_o = 0
				if (outlier_reject(d_r, pr, mac)) d_r = 0

				has_mac[mac] = 1
				if (dir == 1) {
					drx[mac] += d_r; dtx[mac] += d_o
				} else {
					drx[mac] += d_o; dtx[mac] += d_r
				}
			}
			close(dump_f)
			printf "#ct\n" > next_cache
			for (k in seen_flow) {
				printf "%s\t%.0f\t%.0f\t%d\n", k, cur_o[k], cur_r[k], now > next_cache
			}
			for (k in prev_o) {
				if (!(k in seen_flow) && (now - prev_ts[k]) <= 120) {
					printf "%s\t%.0f\t%.0f\t%d\n", k, prev_o[k], prev_r[k], prev_ts[k] > next_cache
				}
			}
			close(next_cache)
			for (m in has_mac) {
				cum_rx[m] += drx[m]
				cum_tx[m] += dtx[m]
				printf "CTD\t%s\t%.0f\t%.0f\n", m, drx[m], dtx[m]
			}
			for (m in cum_rx) {
				printf "CTC\t%s\t%.0f\t%.0f\n", m, cum_rx[m], cum_tx[m]
			}
		}
	'
	mv -f "${_ucc_ct_cache}.tmp.$$" "$_ucc_ct_cache" 2>/dev/null || rm -f "${_ucc_ct_cache}.tmp.$$"
	[ "$_ucc_rm_dump" = "1" ] && rm -f "$_ucc_dump"
}

# Prepare v1->v2 migration without writing schema.ver=2 before snaps.tsv has #v2.
# Preserves daily.tsv / monthly.tsv column order when cur_schema == 2 (1e10ae8e upgrade without #v2 headers).
usage_prepare_migration() {
	_upm_snap=$1
	_upm_daily=$2
	_upm_monthly=$3
	_upm_schema=$4
	read -r _upm_cur < "$_upm_schema" 2>/dev/null || _upm_cur=1
	_UPM_MIGRATING=0
	if [ "$_upm_cur" != "2" ]; then
		if [ -s "$_upm_daily" ]; then
			read -r _upm_d1 < "$_upm_daily" 2>/dev/null || _upm_d1=""
			if [ "$_upm_d1" != "#v2" ]; then
				{
					printf '#v2\n'
					awk -F'\t' '/^#/ { next } NF>=4 { if (NF>=5 && $5!="") printf "%s\t%s\t%s\t%s\t%s\n", $1, $2, $4, $3, $5; else printf "%s\t%s\t%s\t%s\n", $1, $2, $4, $3 }' "$_upm_daily"
				} > "${_upm_daily}.mig.$$" && mv -f "${_upm_daily}.mig.$$" "$_upm_daily"
			fi
		fi
		if [ -s "$_upm_monthly" ]; then
			read -r _upm_m1 < "$_upm_monthly" 2>/dev/null || _upm_m1=""
			if [ "$_upm_m1" != "#v2" ]; then
				{
					printf '#v2\n'
					awk -F'\t' '/^#/ { next } NF>=5 { if (NF>=6 && $6!="") printf "%s\t%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $5, $4, $6; else printf "%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $5, $4 }' "$_upm_monthly"
				} > "${_upm_monthly}.mig.$$" && mv -f "${_upm_monthly}.mig.$$" "$_upm_monthly"
			fi
		fi
	fi
	if [ -s "$_upm_snap" ]; then
		read -r _upm_s1 < "$_upm_snap" 2>/dev/null || _upm_s1=""
		[ "$_upm_s1" != "#v2" ] && _UPM_MIGRATING=1
	fi
}

# Flush pending RAM accumulator from a previous calendar day before starting the new day (keeping all/internet separate).
usage_flush_previous_day() {
	_ufp_pday=$1
	_ufp_pmonth=${_ufp_pday%??}
	mkdir -p "$USAGE_DIR"
	touch "$DAILY" "$MONTHLY"
	awk -F'\t' -v pday="$_ufp_pday" -v ram_f="$RAM_STATE" -v daily_f="$DAILY" '
		BEGIN {
			while ((getline line < ram_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 14 && a[1] != "" && a[10] == pday) {
					m = a[1]
					if (n >= 18) {
						ar = a[13] + 0; at = a[14] + 0
						ir = a[17] + 0; it = a[18] + 0
					} else if (a[2] == "CT") {
						ar = 0; at = 0; ir = a[13] + 0; it = a[14] + 0
					} else {
						ar = a[13] + 0; at = a[14] + 0; ir = 0; it = 0
					}
					if (ar > 0 || at > 0) { k = m SUBSEP "all"; prx[k] = ar; ptx[k] = at; has_p[k] = 1; pm_k[k] = m "\tall" }
					if (ir > 0 || it > 0) { k = m SUBSEP "internet"; prx[k] = ir; ptx[k] = it; has_p[k] = 1; pm_k[k] = m "\tinternet" }
				}
			}
			close(ram_f)
			printf "#v2\n"
			while ((getline line < daily_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n < 4 || a[2] == "") continue
				scp = (n >= 5 && a[5] == "internet") ? "internet" : "all"
				if (a[1] == pday) {
					k = a[2] SUBSEP scp
					drx[k] = a[3] + 0; dtx[k] = a[4] + 0; seen[k] = 1; pm_k[k] = a[2] "\t" scp
				} else {
					if (scp == "internet") printf "%s\t%s\t%.0f\t%.0f\tinternet\n", a[1], a[2], a[3]+0, a[4]+0
					else printf "%s\t%s\t%.0f\t%.0f\n", a[1], a[2], a[3]+0, a[4]+0
				}
			}
			close(daily_f)
			for (k in has_p) seen[k] = 1
			for (k in seen) {
				split(pm_k[k], p, "\t")
				if (p[2] == "internet") printf "%s\t%s\t%.0f\t%.0f\tinternet\n", pday, p[1], drx[k] + prx[k], dtx[k] + ptx[k]
				else printf "%s\t%s\t%.0f\t%.0f\n", pday, p[1], drx[k] + prx[k], dtx[k] + ptx[k]
			}
		}
	' > "${DAILY}.roll.$$" && mv -f "${DAILY}.roll.$$" "$DAILY"
	awk -F'\t' -v pday="$_ufp_pday" -v pmon="$_ufp_pmonth" -v ram_f="$RAM_STATE" -v monthly_f="$MONTHLY" '
		BEGIN {
			while ((getline line < ram_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 14 && a[1] != "" && a[10] == pday) {
					m = a[1]
					if (n >= 18) {
						ar = a[13] + 0; at = a[14] + 0
						ir = a[17] + 0; it = a[18] + 0
					} else if (a[2] == "CT") {
						ar = 0; at = 0; ir = a[13] + 0; it = a[14] + 0
					} else {
						ar = a[13] + 0; at = a[14] + 0; ir = 0; it = 0
					}
					if (ar > 0 || at > 0) { k = m SUBSEP "all"; prx[k] = ar; ptx[k] = at; has_p[k] = 1; pm_k[k] = m "\tall" }
					if (ir > 0 || it > 0) { k = m SUBSEP "internet"; prx[k] = ir; ptx[k] = it; has_p[k] = 1; pm_k[k] = m "\tinternet" }
				}
			}
			close(ram_f)
			printf "#v2\n"
			while ((getline line < monthly_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 5 && a[1] ~ /^[0-9]{6}$/ && a[2] != "") {
					scp = (n >= 6 && a[6] == "internet") ? "internet" : "all"
					k = a[1] SUBSEP a[2] SUBSEP scp
					ip_m[k] = a[3]; rx_m[k] += a[4] + 0; tx_m[k] += a[5] + 0
					row_k[k] = a[1] "\t" a[2] "\t" scp
				}
			}
			close(monthly_f)
			for (k in has_p) {
				split(pm_k[k], p, "\t")
				mk = pmon SUBSEP p[1] SUBSEP p[2]
				if (!(mk in row_k)) row_k[mk] = pmon "\t" p[1] "\t" p[2]
				rx_m[mk] += prx[k]; tx_m[mk] += ptx[k]
			}
			for (k in row_k) {
				split(row_k[k], p, "\t")
				if (p[3] == "internet") printf "%s\t%s\t%s\t%.0f\t%.0f\tinternet\n", p[1], p[2], ip_m[k], rx_m[k], tx_m[k]
				else printf "%s\t%s\t%s\t%.0f\t%.0f\n", p[1], p[2], ip_m[k], rx_m[k], tx_m[k]
			}
		}
	' > "${MONTHLY}.roll.$$" && mv -f "${MONTHLY}.roll.$$" "$MONTHLY"
}

# Lock-busy fallback for stats/rates: return last snapshot from /tmp/pilot-usage-ram without updating acc_wan/acc_cli.
usage_emit_ram_fallback() {
	_uer_mode=${1:-stats}
	_uer_want_ifs=${2:-}
	_uer_wan_dev=${3:-wan}
	_uer_ram=/tmp/pilot-usage-ram

	if [ "$_uer_mode" = "stats" ]; then
		read_stats_ifaces "${_uer_want_ifs:-$_uer_wan_dev}" "$_uer_wan_dev"
		[ -n "$_RSI_UPTIME" ] && printf 'uptime_s=%s\n' "$_RSI_UPTIME"
		[ -n "$_RSI_OUT" ] && printf '%s\n' "$_RSI_OUT"
		printf 'dev_cached=1\n'
		[ -s "$_uer_ram" ] || return 0
		awk -F'\t' '
			NR==1 && $1 ~ /^#ram / {
				n = split($1, h, " ")
				prev_dt = (n >= 5) ? (h[5] + 0) : 0
				next
			}
			/^#/ { next }
			NF >= 16 && $1 != "" {
				m = $1; csrc = $2
				out_rx = 0; out_tx = 0
				if (csrc == "W") { out_rx = $3 + 0; out_tx = $4 + 0 }
				else if (csrc == "N") { out_rx = $5 + 0; out_tx = $6 + 0 }
				else if (csrc ~ /^E:/) { out_rx = $8 + 0; out_tx = $9 + 0 }
				else if (csrc == "CT") { out_rx = $11 + 0; out_tx = $12 + 0 }
				drx = $15 + 0; dtx = $16 + 0
				wconn = (NF >= 19) ? ($19 + 0) : 0
				partial = (NF >= 21) ? ($21 + 0) : 0
				rsn = (NF >= 22 && $22 != "") ? $22 : "none"
				scp = (NF >= 24 && $24 != "") ? $24 : (csrc == "CT" ? "internet" : "all")
				if (csrc != "" && csrc != "NONE") {
					printf "dev_counter=%s|%.0f|%.0f|%s\n", m, out_rx, out_tx, csrc
					if (prev_dt > 0) printf "dev_rate=%s|%.1f|%.1f|%s\n", m, drx / prev_dt, dtx / prev_dt, csrc
					if (wconn > 0) printf "dev_wconn=%s|%d\n", m, wconn
				}
				printf "dev_meta=%s|%s|%d|%s\n", m, scp, partial, rsn
			}
		' "$_uer_ram"
		return 0
	fi

	if [ "$_uer_mode" = "rates" ]; then
		_uer_now=$(date +%s 2>/dev/null || echo 0)
		if [ ! -s "$_uer_ram" ]; then
			printf '{"timestamp":%d,"cached":true,"rates":[]}\n' "$_uer_now"
			return 0
		fi
		awk -F'\t' -v now_ts="$_uer_now" '
			function jesc(s,   t) { t = s; gsub(/\\/, "\\\\", t); gsub(/"/, "\\\"", t); return t }
			function api_source(src) {
				if (src == "W") return "wifi"
				if (src ~ /^E:/) return "port"
				if (src == "N") return "netdev"
				if (src == "CT") return "conntrack"
				return "none"
			}
			NR==1 && $1 ~ /^#ram / {
				n = split($1, h, " ")
				if (n >= 2 && h[2] + 0 > 0) hdr_ts = h[2] + 0
				prev_dt = (n >= 5) ? (h[5] + 0) : 0
				next
			}
			/^#/ { next }
			NF >= 16 && $1 != "" { rows[++cnt] = $0 }
			END {
				ts_out = (hdr_ts > 0 ? hdr_ts : now_ts)
				printf "{\"timestamp\":%d,\"cached\":true,\"rates\":[", ts_out
				for (i = 1; i <= cnt; i++) {
					split(rows[i], a, "\t")
					m = a[1]; csrc = a[2]
					out_rx = 0; out_tx = 0; has_val = 1
					if (csrc == "W") { out_rx = a[3] + 0; out_tx = a[4] + 0 }
					else if (csrc == "N") { out_rx = a[5] + 0; out_tx = a[6] + 0 }
					else if (csrc ~ /^E:/) { out_rx = a[8] + 0; out_tx = a[9] + 0 }
					else if (csrc == "CT") { out_rx = a[11] + 0; out_tx = a[12] + 0 }
					else { has_val = 0 }
					drx = a[15] + 0; dtx = a[16] + 0
					ip = (length(a) >= 20) ? a[20] : ""
					partial = (length(a) >= 21) ? (a[21] + 0) : 0
					rsn = (length(a) >= 22) ? a[22] : ""
					scp = (length(a) >= 24 && a[24] != "") ? a[24] : (csrc == "CT" ? "internet" : "all")
					if (i > 1) printf ","
					asrc = api_source(csrc)
					rsn_json = (rsn != "" && rsn != "none" ? ("\"" jesc(rsn) "\"") : "null")
					if (has_val) {
						if (prev_dt > 0) {
							rx_r = sprintf("%.1f", drx / prev_dt)
							tx_r = sprintf("%.1f", dtx / prev_dt)
						} else {
							rx_r = "null"; tx_r = "null"
						}
						printf "{\"mac\":\"%s\",\"ip\":\"%s\",\"rx_bytes\":%.0f,\"tx_bytes\":%.0f,\"rx_rate\":%s,\"tx_rate\":%s,\"source\":\"%s\",\"scope\":\"%s\",\"partial\":%s,\"accuracy_reason\":%s}",
							m, jesc(ip), out_rx, out_tx, rx_r, tx_r, asrc, scp, (partial ? "true" : "false"), rsn_json
					} else {
						printf "{\"mac\":\"%s\",\"ip\":\"%s\",\"rx_bytes\":null,\"tx_bytes\":null,\"rx_rate\":null,\"tx_rate\":null,\"source\":\"%s\",\"scope\":\"%s\",\"partial\":%s,\"accuracy_reason\":%s}",
							m, jesc(ip), asrc, scp, (partial ? "true" : "false"), rsn_json
					}
				}
				print "]}"
			}
		' "$_uer_ram"
	fi
}

# Unified read-only counter & tiered accounting engine shared by stats, client-rates, client-usage, and cron.
# Modes: stats | rates | usage | cron_ram
usage_run_tick() {
	_urt_mode=${1:-stats}
	_urt_wan_dev=${2:-wan}
	_urt_wan_rx=${3:-0}
	_urt_wan_tx=${4:-0}
	_urt_uptime=${5:-0}
	_urt_filter_mac=${6:-}
	_urt_tuns=${7:-}
	_urt_want_ifs=${8:-}
	_urt_cu_flush=${9:-}

	USAGE_DIR=/etc/vpnsplit/client-usage
	SNAP=$USAGE_DIR/snaps.tsv
	DAILY=$USAGE_DIR/daily.tsv
	MONTHLY=$USAGE_DIR/monthly.tsv
	PORTS=$USAGE_DIR/ports.tsv
	SCHEMA_VER=$USAGE_DIR/schema.ver
	RAM_STATE=/tmp/pilot-usage-ram
	WAN_STATE=/tmp/pilot-usage-wan

	_ul_fast=0
	case "$_urt_mode" in stats|rates) _ul_fast=1 ;; esac

	if command -v flock >/dev/null 2>&1; then
		(
			_ul_i=0
			_ul_got=0
			_ul_max=25
			[ "$_ul_fast" = "1" ] && _ul_max=5
			while [ "$_ul_i" -lt "$_ul_max" ]; do
				if flock -x -n 9 2>/dev/null; then
					_ul_got=1
					break
				fi
				_ul_i=$((_ul_i + 1))
				if [ "$_ul_fast" = "1" ]; then
					sleep 0.1 2>/dev/null || break
				else
					sleep 0.2 2>/dev/null || sleep 1
				fi
			done
			if [ "$_ul_got" != "1" ]; then
				if [ "$_ul_fast" = "1" ]; then
					usage_emit_ram_fallback "$_urt_mode" "$_urt_want_ifs" "$_urt_wan_dev"
					exit 0
				fi
				[ "$_urt_mode" = "usage" ] && echo "client-usage lock busy" >&2
				exit 1
			fi
			usage_run_tick_locked
			_urt_rc=$?
			flock -u 9 2>/dev/null || true
			exit $_urt_rc
		) 9>"/tmp/pilot-usage.lock"
		return $?
	fi

	if ! usage_lock_acquire_mkdir "$_ul_fast"; then
		if [ "$_ul_fast" = "1" ]; then
			usage_emit_ram_fallback "$_urt_mode" "$_urt_want_ifs" "$_urt_wan_dev"
			return 0
		fi
		[ "$_urt_mode" = "usage" ] && echo "client-usage lock busy" >&2
		return 1
	fi
	usage_run_tick_locked
	_urt_rc=$?
	usage_lock_release_mkdir
	return $_urt_rc
}

usage_run_tick_locked() {
	umask 077
	day=$(date +%Y%m%d)
	month=${day%??}
	now_ts=$(date +%s)

	_urt_prev_day=""
	_urt_prev_ts=0
	_urt_prev_up=0
	if [ -s "$RAM_STATE" ]; then
		read -r _urt_hdr < "$RAM_STATE" || true
		case "$_urt_hdr" in
			"#ram "*)
				IFS=' ' read -r _ _urt_prev_ts _urt_prev_day _urt_prev_up _ <<EOF
$_urt_hdr
EOF
				;;
		esac
	fi

	_urt_dt=0
	if [ -n "$_urt_uptime" ] && [ "$_urt_uptime" != "0" ] && [ -n "$_urt_prev_up" ] && [ "$_urt_prev_up" != "0" ]; then
		_urt_dt=$(awk -v cu="$_urt_uptime" -v pu="$_urt_prev_up" 'BEGIN { d = cu - pu; if (pu > 0 && d > 0 && d <= 120) printf "%.3f", d; else print 0 }')
	fi
	if [ "$_urt_dt" = "0" ] && [ "${_urt_prev_ts:-0}" -gt 0 ] 2>/dev/null && [ "$now_ts" -gt "$_urt_prev_ts" ]; then
		_urt_dsec=$((now_ts - _urt_prev_ts))
		[ "$_urt_dsec" -le 120 ] && _urt_dt=$_urt_dsec
	fi

	_urt_snap_v2=1
	if [ -s "$SNAP" ]; then
		read -r _urt_s1 < "$SNAP" 2>/dev/null || _urt_s1=""
		[ "$_urt_s1" != "#v2" ] && _urt_snap_v2=0
	fi
	_urt_schema_val=""
	[ -f "$SCHEMA_VER" ] && read -r _urt_schema_val < "$SCHEMA_VER" 2>/dev/null || _urt_schema_val=""
	_urt_mig_pending=0
	if [ "$_urt_snap_v2" = "0" ]; then
		_urt_mig_pending=1
	elif [ "$_urt_schema_val" != "2" ] && { [ -s "$SNAP" ] || [ -s "$DAILY" ] || [ -s "$MONTHLY" ]; }; then
		_urt_mig_pending=1
	fi

	_urt_day_rollover=0
	if [ -n "$_urt_prev_day" ] && [ "$_urt_prev_day" != "$day" ] && [ -s "$RAM_STATE" ]; then
		_urt_day_rollover=1
		[ "$_urt_snap_v2" = "1" ] && usage_flush_previous_day "$_urt_prev_day"
	fi

	_urt_flush=0
	if [ "$_urt_day_rollover" = "1" ] || [ "$_urt_mig_pending" = "1" ]; then
		_urt_flush=1
	elif [ "$_urt_mode" = "usage" ] && { [ "$_urt_cu_flush" = "force" ] || [ "$_urt_cu_flush" = "cron" ]; }; then
		_urt_flush_min=60
		[ "$_urt_cu_flush" = "cron" ] && _urt_flush_min=300
		_urt_flush_at_f=/tmp/pilot-usage-flush-at
		_urt_flush_at=0
		[ -s "$_urt_flush_at_f" ] && read -r _urt_flush_at < "$_urt_flush_at_f" 2>/dev/null || _urt_flush_at=0
		case "$_urt_flush_at" in *[!0-9]*|"") _urt_flush_at=0 ;; esac
		if [ "$_urt_flush_at" = "0" ] || [ $((now_ts - _urt_flush_at)) -ge "$_urt_flush_min" ] || [ "$now_ts" -lt "$_urt_flush_at" ]; then
			_urt_flush=1
		fi
	fi

	_UPM_MIGRATING=0
	if [ "$_urt_flush" = "1" ]; then
		mkdir -p "$USAGE_DIR"
		usage_prepare_migration "$SNAP" "$DAILY" "$MONTHLY" "$SCHEMA_VER"
		[ "$_UPM_MIGRATING" = "1" ] && _urt_snap_v2=0
	fi

	usage_detect_platform "$_urt_wan_dev" "$_urt_tuns" "$_urt_mode" "$now_ts"

	_urt_tier_override=""
	if [ -s "$WAN_STATE" ]; then
		IFS=$(printf '\t') read -r _urt_tier_override _ < "$WAN_STATE" 2>/dev/null || _urt_tier_override=""
		case "$_urt_tier_override" in ""|"#wan"*) _urt_tier_override="" ;; esac
	fi

	_urt_cur=/tmp/pilot-usage-cur.$$
	: > "$_urt_cur"
	dump_wifi_stations states >> "$_urt_cur"
	dump_wired_port_counters states >> "$_urt_cur"
	{
		awk 'NF>=3 { print "L\t" tolower($2) "\t" $3 }' "${PILOT_DHCP_LEASES:-/tmp/dhcp.leases}" 2>/dev/null
		awk 'NR>1 && $6=="br-lan" && $4!="00:00:00:00:00:00" { print "A\t" tolower($4) "\t" $1 }' "${PILOT_PROC_NET_ARP:-/proc/net/arp}" 2>/dev/null
		ip -4 neigh show dev br-lan 2>/dev/null | awk '$2=="lladdr" && $1 ~ /^[0-9.]+$/ { print "A\t" tolower($3) "\t" $1 }'
	} >> "$_urt_cur"

	# Decide fallback tier for clients without direct Wi-Fi / single-MAC port counters.
	# Hardware offload is checked BEFORE SFE.
	_urt_fb_tier="netdev"
	if [ "$_UD_HW_OFFLOAD" = "1" ] || [ "$_urt_tier_override" = "ct" ]; then
		if [ "$_UD_CT_AVAIL" = "1" ]; then
			_urt_fb_tier="ct"
		elif [ "$_UD_EGRESS_OK" = "1" ]; then
			_urt_fb_tier="netdev"
		else
			_urt_fb_tier="none"
		fi
	elif [ "$_UD_SFE" = "1" ]; then
		if [ "$_UD_EGRESS_OK" = "1" ]; then
			_urt_fb_tier="netdev"
		elif [ "$_UD_CT_AVAIL" = "1" ]; then
			_urt_fb_tier="ct"
		else
			_urt_fb_tier="none"
		fi
	elif [ "$_UD_EGRESS_OK" != "1" ]; then
		if [ "$_UD_CT_AVAIL" = "1" ]; then
			_urt_fb_tier="ct"
		else
			_urt_fb_tier="none"
		fi
	fi

	_UCN_REBASED=0
	_UCN_EGRESS_FAIL=0
	_UCN_FROM_CACHE=0
	if [ "$_urt_fb_tier" = "netdev" ]; then
		_urt_mac_list=""
		if [ "$_urt_mode" = "usage" ]; then
			_urt_mac_list=$(awk -F'\t' '$1=="L" || $1=="W" || $1=="E" { if (!seen[$2]++) { print $2; if (++c >= 64) exit } }' "$_urt_cur")
		fi
		if usage_collect_netdev "$_urt_mode" "$_urt_mac_list" "$now_ts" >> "$_urt_cur"; then
			:
		else
			if [ "$_UD_CT_AVAIL" = "1" ]; then
				_urt_fb_tier="ct"
			else
				_urt_fb_tier="none"
			fi
		fi
	fi

	# Sample /proc/uptime and WAN /proc/net/dev right beside client counters in ALL modes (eliminates skew).
	if [ "$_urt_mode" = "stats" ]; then
		read_stats_ifaces "${_urt_want_ifs:-$_urt_wan_dev}" "$_urt_wan_dev"
		[ -n "$_RSI_UPTIME" ] && _urt_uptime=$_RSI_UPTIME
		_urt_wan_rx=$_RSI_WAN_RX
		_urt_wan_tx=$_RSI_WAN_TX
		[ -n "$_RSI_UPTIME" ] && printf 'uptime_s=%s\n' "$_RSI_UPTIME"
		[ -n "$_RSI_OUT" ] && printf '%s\n' "$_RSI_OUT"
	elif [ -z "$_urt_uptime" ] || [ "$_urt_uptime" = "0" ]; then
		read_wan_uptime_counters "$_urt_wan_dev"
		[ -n "$_RWU_UPTIME" ] && _urt_uptime=$_RWU_UPTIME
		_urt_wan_rx=$_RWU_RX
		_urt_wan_tx=$_RWU_TX
	fi
	if [ -n "$_urt_uptime" ] && [ "$_urt_uptime" != "0" ] && [ -n "$_urt_prev_up" ] && [ "$_urt_prev_up" != "0" ]; then
		_urt_dt=$(awk -v cu="$_urt_uptime" -v pu="$_urt_prev_up" 'BEGIN { d = cu - pu; if (pu > 0 && d > 0 && d <= 120) printf "%.3f", d; else print 0 }')
	fi
	if [ "$_urt_dt" = "0" ] && [ "${_urt_prev_ts:-0}" -gt 0 ] 2>/dev/null && [ "$now_ts" -gt "$_urt_prev_ts" ]; then
		_urt_dsec=$((now_ts - _urt_prev_ts))
		[ "$_urt_dsec" -le 120 ] && _urt_dt=$_urt_dsec
	fi

	_urt_need_ct=0
	if [ "$_urt_fb_tier" = "ct" ]; then
		_urt_need_ct=1
	elif [ "$_UD_CT_AVAIL" = "1" ] && { [ "$_UD_WIFI_NSS" = "1" ] || [ "$_UD_MTK_WED" = "1" ]; }; then
		# On NSS/WED without ct-tier clients, read conntrack at most once every 20s.
		_urt_ct_at_f=/tmp/pilot-usage-ct-at
		_urt_ct_at=0
		[ -s "$_urt_ct_at_f" ] && read -r _urt_ct_at < "$_urt_ct_at_f" 2>/dev/null || _urt_ct_at=0
		case "$_urt_ct_at" in *[!0-9]*|"") _urt_ct_at=0 ;; esac
		if [ "$_urt_ct_at" = "0" ] || [ $((now_ts - _urt_ct_at)) -ge 20 ] || [ "$now_ts" -lt "$_urt_ct_at" ]; then
			_urt_need_ct=1
			printf '%s\n' "$now_ts" > "${_urt_ct_at_f}.tmp.$$" 2>/dev/null && mv -f "${_urt_ct_at_f}.tmp.$$" "$_urt_ct_at_f" 2>/dev/null || rm -f "${_urt_ct_at_f}.tmp.$$"
		fi
	fi
	if [ "$_urt_need_ct" = "1" ] && [ "$_UD_CT_AVAIL" = "1" ]; then
		usage_collect_conntrack "$_urt_cur" "$_urt_dt" "$now_ts" "$_UD_IS_MTK" >> "$_urt_cur"
	fi

	_urt_out=/tmp/pilot-usage-out.$$
	awk -F'\t' \
		-v mode="$_urt_mode" \
		-v flush="$_urt_flush" \
		-v day="$day" \
		-v month="$month" \
		-v now_ts="$now_ts" \
		-v dt="$_urt_dt" \
		-v uptime_s="$_urt_uptime" \
		-v wan_rx="$_urt_wan_rx" \
		-v wan_tx="$_urt_wan_tx" \
		-v filter="$_urt_filter_mac" \
		-v snap_f="$SNAP" \
		-v daily_f="$DAILY" \
		-v monthly_f="$MONTHLY" \
		-v ports_f="$PORTS" \
		-v ram_f="$RAM_STATE" \
		-v wan_f="$WAN_STATE" \
		-v next_ram="${RAM_STATE}.tmp.$$" \
		-v next_wan="${WAN_STATE}.tmp.$$" \
		-v next_ports="${_urt_out}.ports" \
		-v next_snap="${_urt_out}.snap" \
		-v migrating="$_UPM_MIGRATING" \
		-v snap_v2="$_urt_snap_v2" \
		-v fb_tier="$_urt_fb_tier" \
		-v sw_offload="$_UD_SW_OFFLOAD" \
		-v hw_offload="$_UD_HW_OFFLOAD" \
		-v wifi_nss="$_UD_WIFI_NSS" \
		-v mtk_wed="$_UD_MTK_WED" \
		-v is_mtk="$_UD_IS_MTK" \
		-v ct_acct="$_UD_CT_ACCT" \
		-v ct_avail="$_UD_CT_AVAIL" \
		-v egress_ok="$_UD_EGRESS_OK" \
		-v egress_fail="$_UCN_EGRESS_FAIL" \
		-v nd_rebased="$_UCN_REBASED" \
		-v nd_cached="$_UCN_FROM_CACHE" \
		-v ft_devs="${_UD_FT_LAN_DEVS:-br-lan}" \
	'
		function calc_wrap_win(spd_mbps,   eff_dt, spd, cap) {
			eff_dt = (dt + 0 >= 1) ? (dt + 0) : 5
			spd = (spd_mbps + 0 > 0) ? (spd_mbps + 0) : 1000
			cap = spd * 125000 * eff_dt * 1.5
			if (cap < 16000000) cap = 16000000
			if (cap > 268435456) cap = 268435456
			return cap
		}
		function delta(cur_v, prev_v, allow_wrap, win,   before, w) {
			if (cur_v >= prev_v) return cur_v - prev_v
			if (allow_wrap + 0 == 1 && prev_v >= (4294967296 - win) && prev_v < 4294967296 && cur_v < win) {
				before = 4294967296 - prev_v
				w = before + cur_v
				if (w <= win) return w
			}
			return cur_v
		}
		function rate_delta(cur_v, prev_v, allow_wrap, win,   before, w) {
			if (cur_v >= prev_v) return cur_v - prev_v
			if (allow_wrap + 0 == 1 && prev_v >= (4294967296 - win) && prev_v < 4294967296 && cur_v < win) {
				before = 4294967296 - prev_v
				w = before + cur_v
				if (w <= win) return w
			}
			return 0
		}
		function add_mac(m) {
			if (m != "" && !(m in seen)) {
				seen[m] = 1
				mac_order[++num_mac] = m
			}
		}
		function jesc(s,   t) {
			t = s
			gsub(/\\/, "\\\\", t)
			gsub(/"/, "\\\"", t)
			return t
		}
		function api_source(src) {
			if (src == "W") return "wifi"
			if (src ~ /^E:/) return "port"
			if (src == "N") return "netdev"
			if (src == "CT") return "conntrack"
			return "none"
		}
		BEGIN {
			if (snap_v2 + 0 == 1) {
				while ((getline line < snap_f) > 0) {
					if (line ~ /^#/) continue
					n = split(line, a, "\t")
					if (n < 5 || a[1] == "") continue
					has_snap[a[1]] = 1
					swifirx[a[1]] = a[2] + 0; swifitx[a[1]] = a[3] + 0
					snftrx[a[1]] = a[4] + 0; snfttx[a[1]] = a[5] + 0
					if (n >= 8) {
						sportif[a[1]] = a[6]; sportrx[a[1]] = a[7] + 0; sporttx[a[1]] = a[8] + 0
					}
					if (n >= 11) {
						s_src[a[1]] = a[9]; s_ctrx[a[1]] = a[10] + 0; s_cttx[a[1]] = a[11] + 0
					}
					if (n >= 12) {
						s_wconn[a[1]] = a[12] + 0
					}
				}
				close(snap_f)
			}
			while ((getline line < ports_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 4 && a[1] != "" && a[2] != "") {
					pmac[a[1]] = a[2]; prx_prev[a[1]] = a[3] + 0; ptx_prev[a[1]] = a[4] + 0
				}
			}
			close(ports_f)
			while ((getline line < daily_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n < 4) continue
				if (a[1] == day && a[2] != "") {
					dscp = (n >= 5 && a[5] == "internet") ? "internet" : "all"
					if (dscp == "internet") {
						today_inet_rx[a[2]] += a[3] + 0; today_inet_tx[a[2]] += a[4] + 0
					} else {
						today_all_rx[a[2]] += a[3] + 0; today_all_tx[a[2]] += a[4] + 0
					}
				}
			}
			close(daily_f)

			has_ram = 0
			while ((getline line < ram_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 12 && a[1] != "") {
					has_ram = 1
					m = a[1]
					r_src[m] = a[2]
					rwifirx[m] = a[3] + 0; rwifitx[m] = a[4] + 0
					rnftrx[m] = a[5] + 0; rnfttx[m] = a[6] + 0
					rportif[m] = a[7]; rportrx[m] = a[8] + 0; rporttx[m] = a[9] + 0
					if (rportif[m] != "") ram_pmac[rportif[m]] = m
					if (n >= 14 && a[10] == day && migrating + 0 == 0 && snap_v2 + 0 == 1) {
						if (n >= 18) {
							pend_all_rx[m] = a[13] + 0; pend_all_tx[m] = a[14] + 0
							pend_inet_rx[m] = a[17] + 0; pend_inet_tx[m] = a[18] + 0
						} else if (a[2] == "CT") {
							pend_inet_rx[m] = a[13] + 0; pend_inet_tx[m] = a[14] + 0
						} else {
							pend_all_rx[m] = a[13] + 0; pend_all_tx[m] = a[14] + 0
						}
					}
					if (n >= 19) r_wconn[m] = a[19] + 0
				}
			}
			close(ram_f)

			while ((getline line < wan_f) > 0) {
				if (line ~ /^#/) continue
				n = split(line, a, "\t")
				if (n >= 9) {
					tier_override = a[1]
					wan_inacc = a[2] + 0
					wan_reason = a[3]
					miss_streak = a[4] + 0
					acc_wan = a[5] + 0
					acc_cli = a[6] + 0
					p_wan_rx = a[7] + 0
					p_wan_tx = a[8] + 0
					p_wan_up = a[9] + 0
					ok_streak = (n >= 10) ? (a[10] + 0) : 0
					has_wan_prev = 1
				}
			}
			close(wan_f)
		}
		$1=="W" {
			add_mac($2)
			wifi_rx[$2] += $3 + 0; wifi_tx[$2] += $4 + 0; has_wifi[$2] = 1
			if ($5 + 0 > wifi_spd[$2]) wifi_spd[$2] = $5 + 0
			if (NF >= 6 && ($6 + 0 > 0) && (!($2 in wifi_conn) || ($6 + 0 < wifi_conn[$2]))) wifi_conn[$2] = $6 + 0
			if (NF >= 7 && ($7 + 0 == 1)) wifi_has64[$2] = 1
			next
		}
		$1=="E" {
			add_mac($2)
			port_if[$2] = $3; port_rx[$2] = $4 + 0; port_tx[$2] = $5 + 0; has_port[$2] = 1
			port_spd[$2] = $6 + 0
			next
		}
		$1=="M" { multi_port[$2] = 1; next }
		$1=="PP" { port_present[$2] = 1; next }
		$1=="PF" { live_fdb_any[$2] = 1; next }
		$1=="L" { add_mac($2); if (!($2 in lip) && $3 != "") lip[$2] = $3; next }
		$1=="A" { if (!($2 in nip) && $3 != "") nip[$2] = $3; next }
		$1=="N" { add_mac($2); nftrx[$2] += $3 + 0; nfttx[$2] += $4 + 0; has_nd[$2] = 1; next }
		$1=="CTD" { add_mac($2); ct_drx[$2] += $3 + 0; ct_dtx[$2] += $4 + 0; has_ctd[$2] = 1; next }
		$1=="CTC" { add_mac($2); ct_crx[$2] = $3 + 0; ct_ctx[$2] = $4 + 0; has_ctc[$2] = 1; next }
		END {
			for (mp in multi_port) { delete pmac[mp]; delete ram_pmac[mp] }
			for (m in has_port) {
				pif0 = port_if[m]
				if (pif0 != "" && !(pif0 in multi_port)) {
					live_port_owner[pif0] = m
				}
			}
			for (m in today_all_rx) add_mac(m)
			for (m in today_inet_rx) add_mac(m)
			for (m in pend_all_rx) add_mac(m)
			for (m in pend_inet_rx) add_mac(m)
			for (m in sportif) {
				if (sportif[m] != "" && !(sportif[m] in multi_port) && pmac[sportif[m]] == m && !(sportif[m] in live_port_owner)) {
					add_mac(m)
				}
			}

			printf "#ram %d %s %s %s\n", now_ts, day, uptime_s, dt > next_ram
			total_cli_delta = 0
			best_busy = 0; second_busy = 0; busy_mac = ""; busy_rx = 0; busy_tx = 0
			had_src_switch = 0; had_reset = 0; used_nd_live = 0

			for (i = 1; i <= num_mac; i++) {
				m = mac_order[i]
				wr = (m in wifi_rx) ? wifi_rx[m] : 0
				wt = (m in wifi_tx) ? wifi_tx[m] : 0
				wconn = (m in wifi_conn) ? wifi_conn[m] : 0
				whas64 = (m in wifi_has64) ? wifi_has64[m] : 0
				nr = (m in nftrx) ? nftrx[m] : 0
				nt = (m in nfttx) ? nfttx[m] : 0
				cr = (m in ct_crx) ? ct_crx[m] : 0
				ct_t = (m in ct_ctx) ? ct_ctx[m] : 0
				dev_ip = (m in lip) ? lip[m] : ((m in nip) ? nip[m] : "")

				b_src = (has_ram && (m in r_src)) ? r_src[m] : ((m in s_src) ? s_src[m] : "")
				b_wrx = (has_ram && (m in rwifirx)) ? rwifirx[m] : swifirx[m]
				b_wtx = (has_ram && (m in rwifitx)) ? rwifitx[m] : swifitx[m]
				b_wconn = (has_ram && (m in r_wconn)) ? r_wconn[m] : s_wconn[m]
				b_nrx = (has_ram && (m in rnftrx)) ? rnftrx[m] : snftrx[m]
				b_ntx = (has_ram && (m in rnfttx)) ? rnfttx[m] : snfttx[m]
				b_pif = (has_ram && (m in rportif)) ? rportif[m] : sportif[m]
				b_prx = (has_ram && (m in rportrx) && rportif[m] != "") ? rportrx[m] : sportrx[m]
				b_ptx = (has_ram && (m in rporttx) && rportif[m] != "") ? rporttx[m] : sporttx[m]

				drx = 0; dtx = 0
				rdrx = 0; rdtx = 0
				csrc = ""; scope = "all"; is_partial = 0; reason = ""
				is_wired = (m in has_wifi) ? 0 : 1
				pif_out = ""; pr_out = 0; pt_out = 0
				has_val = 0; out_rx = 0; out_tx = 0

				# Keep honest driver Wi-Fi counters (iw without NSS/WED) even if wired/netdev escalated to CT.
				use_wifi = (m in has_wifi) && (wifi_nss + 0 == 0 || ct_avail + 0 == 0) && (mtk_wed + 0 == 0 || ct_avail + 0 == 0)

				idle_pif = (has_ram && (m in rportif) && rportif[m] != "") ? rportif[m] : sportif[m]
				idle_owner = ""
				if (idle_pif != "") {
					idle_owner = (has_ram && (idle_pif in ram_pmac)) ? ram_pmac[idle_pif] : ((idle_pif in pmac) ? pmac[idle_pif] : "")
				}
				idle_port_valid = (idle_pif != "" && (idle_pif in port_present) && !(idle_pif in multi_port) && idle_owner == m && !(idle_pif in live_port_owner) && !(m in live_fdb_any))

				if (migrating + 0 == 1) {
					drx = 0; dtx = 0; rdrx = 0; rdtx = 0
					if (m in has_port) {
						pif_out = port_if[m]; pr_out = port_rx[m]; pt_out = port_tx[m]
						csrc = "E:" pif_out; has_val = 1; out_rx = pr_out; out_tx = pt_out
					} else if (m in has_wifi) {
						csrc = "W"; has_val = 1; out_rx = wr; out_tx = wt
					} else if (m in has_nd) {
						csrc = "N"; has_val = 1; out_rx = nr; out_tx = nt
					}
				} else if (use_wifi) {
					csrc = "W"; scope = "all"
					has_val = 1; out_rx = wr; out_tx = wt
					is_wreset = (b_wconn > 0 && wconn > 0 && wconn < b_wconn) ? 1 : 0
					wwin = calc_wrap_win(wifi_spd[m])
					allow_wwrap = (whas64 == 0 && is_wreset == 0) ? 1 : 0
					if (snap_v2 + 0 == 0) {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
					} else if (b_src == "" || b_src == "W") {
						if (is_wreset || (wr < b_wrx && !allow_wwrap) || (wt < b_wtx && !allow_wwrap)) had_reset = 1
						drx = delta(wr, b_wrx, allow_wwrap, wwin); dtx = delta(wt, b_wtx, allow_wwrap, wwin)
						rdrx = rate_delta(wr, b_wrx, allow_wwrap, wwin); rdtx = rate_delta(wt, b_wtx, allow_wwrap, wwin)
					} else {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
						had_src_switch = 1
					}
					if (wifi_nss + 0 == 1) { is_partial = 1; reason = "wifi_nss_offload" }
					else if (mtk_wed + 0 == 1) { is_partial = 1; reason = "wifi_wed_offload" }
					else if (wan_inacc) { is_partial = 1; reason = (wan_reason != "" ? wan_reason : "wan_mismatch") }
				} else if (m in has_port) {
					pif = port_if[m]; pr = port_rx[m]; pt = port_tx[m]
					csrc = "E:" pif; scope = "all"
					has_val = 1; out_rx = pr; out_tx = pt
					p_owner = (has_ram && (pif in ram_pmac)) ? ram_pmac[pif] : ((pif in pmac) ? pmac[pif] : "")
					if (snap_v2 + 0 == 1 && pif != "" && !(pif in multi_port) && p_owner == m && b_pif == pif && (b_src == "" || b_src == csrc)) {
						base_rx = (has_ram && (m in rportrx) && rportif[m] == pif) ? rportrx[m] : ((pif in prx_prev) ? prx_prev[pif] : b_prx)
						base_tx = (has_ram && (m in rporttx) && rportif[m] == pif) ? rporttx[m] : ((pif in ptx_prev) ? ptx_prev[pif] : b_ptx)
						pwin = calc_wrap_win(port_spd[m])
						if (pr < base_rx || pt < base_tx) had_reset = 1
						drx = delta(pr, base_rx, 1, pwin); dtx = delta(pt, base_tx, 1, pwin)
						rdrx = rate_delta(pr, base_rx, 1, pwin); rdtx = rate_delta(pt, base_tx, 1, pwin)
					} else {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
						if (b_src != "" && b_src != csrc) had_src_switch = 1
					}
					pif_out = pif; pr_out = pr; pt_out = pt
				} else if (idle_port_valid && fb_tier != "ct") {
					pif_out = idle_pif
					pr_out = (has_ram && (m in rportrx) && rportif[m] == idle_pif) ? rportrx[m] : ((idle_pif in prx_prev) ? prx_prev[idle_pif] : b_prx)
					pt_out = (has_ram && (m in rporttx) && rportif[m] == idle_pif) ? rporttx[m] : ((idle_pif in ptx_prev) ? ptx_prev[idle_pif] : b_ptx)
					csrc = "E:" idle_pif; scope = "all"
					if (sw_offload + 0 == 1 || hw_offload + 0 == 1) { is_partial = 1; reason = "idle_port_offload" }
				} else if (fb_tier == "ct" && ct_avail + 0 == 1) {
					csrc = "CT"; scope = "internet"
					has_val = 1; out_rx = cr; out_tx = ct_t
					if (snap_v2 + 0 == 0) {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
					} else if (b_src != "" && b_src != "CT") {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
						had_src_switch = 1
					} else {
						drx = (m in ct_drx) ? ct_drx[m] : 0
						dtx = (m in ct_dtx) ? ct_dtx[m] : 0
						rdrx = drx; rdtx = dtx
					}
					if (wan_inacc) { is_partial = 1; reason = (wan_reason != "" ? wan_reason : "wan_mismatch") }
				} else if ((m in has_nd) && fb_tier == "netdev") {
					csrc = "N"; scope = "all"
					has_val = 1; out_rx = nr; out_tx = nt
					if (nd_cached + 0 == 1) used_nd_live++
					if (snap_v2 + 0 == 0 || nd_rebased + 0 == 1) {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
					} else if (b_src == "" || b_src == "N" || ((b_nrx > 0 || b_ntx > 0) && b_src != "NONE")) {
						nwin = calc_wrap_win(0)
						drx = delta(nr, b_nrx, 1, nwin); dtx = delta(nt, b_ntx, 1, nwin)
						rdrx = rate_delta(nr, b_nrx, 1, nwin); rdtx = rate_delta(nt, b_ntx, 1, nwin)
					} else {
						drx = 0; dtx = 0; rdrx = 0; rdtx = 0
						had_src_switch = 1
					}
					if (hw_offload + 0 == 1) {
						is_partial = 1
						reason = (ct_acct + 0 == 0 ? "conntrack_acct_disabled" : "wan_mismatch")
					} else if (sw_offload + 0 == 1 && ft_devs == "br-lan") {
						is_partial = 1; reason = "offload_br_lan_fallback"
					} else if (wan_inacc) {
						is_partial = 1; reason = (wan_reason != "" ? wan_reason : "wan_mismatch")
					}
				} else if (idle_port_valid) {
					pif_out = idle_pif
					pr_out = (has_ram && (m in rportrx) && rportif[m] == idle_pif) ? rportrx[m] : ((idle_pif in prx_prev) ? prx_prev[idle_pif] : b_prx)
					pt_out = (has_ram && (m in rporttx) && rportif[m] == idle_pif) ? rporttx[m] : ((idle_pif in ptx_prev) ? ptx_prev[idle_pif] : b_ptx)
					csrc = "E:" idle_pif; scope = "all"
					if (sw_offload + 0 == 1 || hw_offload + 0 == 1) { is_partial = 1; reason = "idle_port_offload" }
				} else {
					csrc = "NONE"; scope = "all"
					is_partial = 1
					if (egress_ok + 0 == 0 || egress_fail + 0 == 1) {
						reason = (ct_acct + 0 == 0 ? "no_netdev_egress_no_acct" : "no_netdev_egress")
					} else if (hw_offload + 0 == 1 && ct_acct + 0 == 0) {
						reason = "conntrack_acct_disabled"
					} else if ((nr + nt) == 0 && (today_all_rx[m] + today_all_tx[m] + today_inet_rx[m] + today_inet_tx[m] + pend_all_rx[m] + pend_all_tx[m] + pend_inet_rx[m] + pend_inet_tx[m]) == 0) {
						reason = "no_counters"
					} else if (wan_inacc) {
						reason = (wan_reason != "" ? wan_reason : "wan_mismatch")
					}
				}

				if (is_mtk + 0 == 1 && csrc != "CT" && (drx >= 4290000000 || dtx >= 4290000000) && dt <= 60) {
					drx = 0; dtx = 0; rdrx = 0; rdtx = 0
				}

				if (pif_out != "" && !(pif_out in multi_port)) {
					next_pmac[pif_out] = m
					next_prx[pif_out] = pr_out
					next_ptx[pif_out] = pt_out
				}

				total_cli_delta += drx + dtx
				if (has_val) {
					sum_d = drx + dtx
					if (sum_d > best_busy) { second_busy = best_busy; best_busy = sum_d; busy_mac = m; busy_rx = drx; busy_tx = dtx }
					else if (sum_d > second_busy) second_busy = sum_d
				}

				if (snap_v2 + 0 == 1 && migrating + 0 == 0) {
					p_all_r = pend_all_rx[m] + (scope == "all" ? drx : 0)
					p_all_t = pend_all_tx[m] + (scope == "all" ? dtx : 0)
					p_inet_r = pend_inet_rx[m] + (scope == "internet" ? drx : 0)
					p_inet_t = pend_inet_tx[m] + (scope == "internet" ? dtx : 0)
				} else {
					p_all_r = 0; p_all_t = 0; p_inet_r = 0; p_inet_t = 0
				}
				all_day_rx = today_all_rx[m] + p_all_r
				all_day_tx = today_all_tx[m] + p_all_t
				inet_day_rx = today_inet_rx[m] + p_inet_r
				inet_day_tx = today_inet_tx[m] + p_inet_t
				day_rx = (scope == "internet") ? inet_day_rx : all_day_rx
				day_tx = (scope == "internet") ? inet_day_tx : all_day_tx

				ram_all_r = (flush + 0 == 1) ? 0 : p_all_r
				ram_all_t = (flush + 0 == 1) ? 0 : p_all_t
				ram_inet_r = (flush + 0 == 1) ? 0 : p_inet_r
				ram_inet_t = (flush + 0 == 1) ? 0 : p_inet_t
				ram_rsn = (reason != "" ? reason : "none")
				printf "%s\t%s\t%.0f\t%.0f\t%.0f\t%.0f\t%s\t%.0f\t%.0f\t%s\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%d\t%s\t%d\t%s\t%d\t%s\n",
					m, csrc, wr, wt, nr, nt, pif_out, pr_out, pt_out, day, cr, ct_t, ram_all_r, ram_all_t, drx, dtx, ram_inet_r, ram_inet_t, wconn, dev_ip, is_partial, ram_rsn, whas64, scope > next_ram

				res_ip[m] = dev_ip
				res_day_rx[m] = day_rx; res_day_tx[m] = day_tx
				res_all_day_rx[m] = all_day_rx; res_all_day_tx[m] = all_day_tx
				res_inet_day_rx[m] = inet_day_rx; res_inet_day_tx[m] = inet_day_tx
				res_p_all_r[m] = p_all_r; res_p_all_t[m] = p_all_t
				res_p_inet_r[m] = p_inet_r; res_p_inet_t[m] = p_inet_t
				res_drx[m] = drx; res_dtx[m] = dtx
				res_rdrx[m] = rdrx; res_rdtx[m] = rdtx
				res_wr[m] = wr; res_wt[m] = wt; res_wconn[m] = wconn
				res_nr[m] = nr; res_nt[m] = nt
				res_pif[m] = pif_out; res_pr[m] = pr_out; res_pt[m] = pt_out
				res_cr[m] = cr; res_ct[m] = ct_t
				res_wired[m] = is_wired
				res_partial[m] = is_partial
				res_src[m] = csrc
				res_scope[m] = scope
				res_reason[m] = reason
				res_has_val[m] = has_val
				res_out_rx[m] = out_rx; res_out_tx[m] = out_tx
			}
			close(next_ram)

			skip_recon = (migrating + 0 == 1 || snap_v2 + 0 == 0 || nd_rebased + 0 == 1 || had_src_switch || had_reset || (nd_cached + 0 == 1 && used_nd_live > 0))
			if (!skip_recon && has_wan_prev && uptime_s + 0 > p_wan_up && (uptime_s + 0 - p_wan_up) >= 1 && (uptime_s + 0 - p_wan_up) <= 20 && wan_rx + 0 >= p_wan_rx && wan_tx + 0 >= p_wan_tx) {
				wan_d = (wan_rx + 0 - p_wan_rx) + (wan_tx + 0 - p_wan_tx)
				acc_wan += wan_d * 0.90
				acc_cli += total_cli_delta
				if (acc_wan >= 2097152) {
					if (acc_cli * 100 < acc_wan * 65) {
						ok_streak = 0
						miss_streak++
						if (miss_streak >= 2) {
							if (fb_tier != "ct" && ct_avail + 0 == 1) {
								tier_override = "ct"
								miss_streak = 0
								ok_streak = 0
								wan_inacc = 0
								wan_reason = ""
							} else {
								wan_inacc = 1
								wan_reason = (ct_acct + 0 == 0 ? "conntrack_acct_disabled" : "wan_mismatch")
								for (ui = 1; ui <= num_mac; ui++) {
									um = mac_order[ui]
									if (!res_partial[um]) {
										res_partial[um] = 1
										res_reason[um] = wan_reason
									}
								}
							}
						}
					} else {
						miss_streak = 0
						wan_inacc = 0
						wan_reason = ""
						if (tier_override == "ct") {
							if (acc_cli * 100 >= acc_wan * 75) {
								ok_streak++
								if (ok_streak >= 3) {
									tier_override = ""
									ok_streak = 0
								}
							} else {
								ok_streak = 0
							}
						}
					}
					acc_wan = 0; acc_cli = 0
				}
			}
			printf "%s\t%d\t%s\t%d\t%.0f\t%.0f\t%.0f\t%.0f\t%s\t%d\n",
				tier_override, wan_inacc, wan_reason, miss_streak, acc_wan, acc_cli, wan_rx + 0, wan_tx + 0, uptime_s, ok_streak > next_wan
			close(next_wan)

			if (flush + 0 == 1 || mode == "usage") {
				if (flush + 0 == 1) printf "#v2\n" > next_snap
				for (i = 1; i <= num_mac; i++) {
					m = mac_order[i]
					if (flush + 0 == 1) {
						printf "%s\t%.0f\t%.0f\t%.0f\t%.0f\t%s\t%.0f\t%.0f\t%s\t%.0f\t%.0f\t%d\n",
							m, res_wr[m], res_wt[m], res_nr[m], res_nt[m], res_pif[m], res_pr[m], res_pt[m], res_src[m], res_cr[m], res_ct[m], res_wconn[m] > next_snap
					}
					printf "%s\t%s\t%.0f\t%.0f\t%.0f\t%.0f\t%d\t%d\t%s\t%s\t%s\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\n",
						m, res_ip[m], res_day_rx[m], res_day_tx[m], res_p_all_r[m], res_p_all_t[m], res_wired[m], res_partial[m], api_source(res_src[m]), res_scope[m], res_reason[m], res_all_day_rx[m], res_all_day_tx[m], res_inet_day_rx[m], res_inet_day_tx[m], res_p_inet_r[m], res_p_inet_t[m], res_day_rx[m], res_day_tx[m] > (next_snap ".daily")
				}
				if (flush + 0 == 1) {
					close(next_snap)
					for (p in next_pmac) {
						printf "%s\t%s\t%.0f\t%.0f\n", p, next_pmac[p], next_prx[p], next_ptx[p] > next_ports
					}
					close(next_ports)
				}
				close(next_snap ".daily")
			}

			if (mode == "stats") {
				for (i = 1; i <= num_mac; i++) {
					m = mac_order[i]
					if (!res_has_val[m]) continue
					printf "dev_counter=%s|%.0f|%.0f|%s\n", m, res_out_rx[m], res_out_tx[m], res_src[m]
					printf "dev_meta=%s|%s|%d|%s\n", m, res_scope[m], res_partial[m], (res_reason[m] != "" ? res_reason[m] : "none")
					if (res_wconn[m] > 0) printf "dev_wconn=%s|%d\n", m, res_wconn[m]
				}
				if (best_busy > 0 && best_busy > second_busy) {
					printf "wifi_busy_mac=%s\nwifi_busy_rx=%.0f\nwifi_busy_tx=%.0f\n", busy_mac, busy_rx, busy_tx
				}
			} else if (mode == "rates") {
				printf "{\"timestamp\":%d,\"rates\":[", now_ts
				for (i = 1; i <= num_mac; i++) {
					m = mac_order[i]
					if (i > 1) printf ","
					asrc = api_source(res_src[m])
					rsn_json = (res_reason[m] != "" ? ("\"" jesc(res_reason[m]) "\"") : "null")
					if (res_has_val[m]) {
						if (dt + 0 > 0) {
							rx_r = sprintf("%.1f", res_rdrx[m] / dt)
							tx_r = sprintf("%.1f", res_rdtx[m] / dt)
						} else {
							rx_r = "null"; tx_r = "null"
						}
						printf "{\"mac\":\"%s\",\"ip\":\"%s\",\"rx_bytes\":%.0f,\"tx_bytes\":%.0f,\"rx_rate\":%s,\"tx_rate\":%s,\"source\":\"%s\",\"scope\":\"%s\",\"partial\":%s,\"accuracy_reason\":%s}",
							m, jesc(res_ip[m]), res_out_rx[m], res_out_tx[m], rx_r, tx_r, asrc, res_scope[m], (res_partial[m] ? "true" : "false"), rsn_json
					} else {
						printf "{\"mac\":\"%s\",\"ip\":\"%s\",\"rx_bytes\":null,\"tx_bytes\":null,\"rx_rate\":null,\"tx_rate\":null,\"source\":\"%s\",\"scope\":\"%s\",\"partial\":%s,\"accuracy_reason\":%s}",
							m, jesc(res_ip[m]), asrc, res_scope[m], (res_partial[m] ? "true" : "false"), rsn_json
					}
				}
				print "]}"
			}
		}
	' "$_urt_cur"

	mv -f "${RAM_STATE}.tmp.$$" "$RAM_STATE" 2>/dev/null || rm -f "${RAM_STATE}.tmp.$$"
	mv -f "${WAN_STATE}.tmp.$$" "$WAN_STATE" 2>/dev/null || rm -f "${WAN_STATE}.tmp.$$"

	if [ "$_urt_flush" = "1" ]; then
		printf '%s\n' "$now_ts" > /tmp/pilot-usage-flush-at.tmp.$$ 2>/dev/null && mv -f /tmp/pilot-usage-flush-at.tmp.$$ /tmp/pilot-usage-flush-at 2>/dev/null || rm -f /tmp/pilot-usage-flush-at.tmp.$$
		if [ ! -s "$MONTHLY" ] && [ -s "$DAILY" ]; then
			{
				printf '#v2\n'
				awk -F'\t' -v cur_f="$_urt_cur" '
					BEGIN {
						while ((getline < cur_f) > 0) {
							if ($1 == "L" && $2 != "" && $3 != "" && !($2 in lip)) lip[$2] = $3
							else if ($1 == "A" && $2 != "" && $3 != "" && !($2 in nip)) nip[$2] = $3
						}
						close(cur_f)
					}
					/^#/ { next }
					NF>=4 && $1 ~ /^[0-9]{6}/ && $2 != "" {
						ym = substr($1, 1, 6)
						scp = (NF >= 5 && $5 == "internet") ? "internet" : "all"
						k = ym SUBSEP $2 SUBSEP scp
						mrx[k] += $3 + 0; mtx[k] += $4 + 0
						keys[k] = ym "\t" $2 "\t" scp
					}
					END {
						for (k in keys) {
							split(keys[k], p, "\t")
							m = p[2]
							ip_v = (m in lip) ? lip[m] : ((m in nip) ? nip[m] : "")
							if (p[3] == "internet") printf "%s\t%s\t%s\t%.0f\t%.0f\tinternet\n", p[1], m, ip_v, mrx[k], mtx[k]
							else printf "%s\t%s\t%s\t%.0f\t%.0f\n", p[1], m, ip_v, mrx[k], mtx[k]
						}
					}
				' "$DAILY" | sort
			} > "$MONTHLY.seed.$$" && mv -f "$MONTHLY.seed.$$" "$MONTHLY"
		fi
		touch "$SNAP" "$DAILY" "$MONTHLY" "$PORTS"
		mv -f "${_urt_out}.snap" "$SNAP.tmp.$$" && mv -f "$SNAP.tmp.$$" "$SNAP"
		if [ -f "${_urt_out}.ports" ]; then
			mv -f "${_urt_out}.ports" "$PORTS.tmp.$$" && mv -f "$PORTS.tmp.$$" "$PORTS"
		else
			: > "$PORTS.tmp.$$" && mv -f "$PORTS.tmp.$$" "$PORTS"
		fi
		{
			printf '#v2\n'
			awk -F'\t' -v day="$day" '/^#/ { next } $1!=day && NF>=4 { print }' "$DAILY" | sort -r | awk -F'\t' '{ if (!sd[$1]++) nd++; if (nd <= 30) print }' | sort
			[ -f "${_urt_out}.snap.daily" ] && awk -F'\t' -v day="$day" '
				{
					ar = $12 + 0; at = $13 + 0; ir = $14 + 0; it = $15 + 0; scp = $10
					if (ar > 0 || at > 0 || scp != "internet") printf "%s\t%s\t%.0f\t%.0f\n", day, $1, ar, at
					if (ir > 0 || it > 0 || scp == "internet") printf "%s\t%s\t%.0f\t%.0f\tinternet\n", day, $1, ir, it
				}
			' "${_urt_out}.snap.daily"
		} > "$DAILY.tmp.$$" && mv -f "$DAILY.tmp.$$" "$DAILY"
		{
			printf '#v2\n'
			awk -F'\t' -v month="$month" -v snap_d="${_urt_out}.snap.daily" '
				BEGIN {
					while ((getline < snap_d) > 0) {
						split($0, s, "\t")
						if (s[1] != "") {
							snap_ip[s[1]] = s[2]
							ar = s[5] + 0; at = s[6] + 0
							ir = s[16] + 0; it = s[17] + 0
							if (ar > 0 || at > 0) {
								ka = s[1] SUBSEP "all"
								snap_drx[ka] = ar; snap_dtx[ka] = at; has_snap[ka] = s[1] "\tall"
							}
							if (ir > 0 || it > 0) {
								ki = s[1] SUBSEP "internet"
								snap_drx[ki] = ir; snap_dtx[ki] = it; has_snap[ki] = s[1] "\tinternet"
							}
						}
					}
					close(snap_d)
				}
				/^#/ { next }
				NF>=5 && $1 ~ /^[0-9]{6}$/ && $2 != "" {
					ym = $1; mac = $2
					scp = (NF >= 6 && $6 == "internet") ? "internet" : "all"
					k = ym SUBSEP mac SUBSEP scp
					ip_m[k] = $3; rx_m[k] += $4 + 0; tx_m[k] += $5 + 0
					row_k[k] = ym "\t" mac "\t" scp
				}
				END {
					for (sk in has_snap) {
						split(has_snap[sk], sp, "\t")
						mac = sp[1]; scp = sp[2]
						k = month SUBSEP mac SUBSEP scp
						if (!(k in row_k)) row_k[k] = month "\t" mac "\t" scp
						if (snap_ip[mac] != "") ip_m[k] = snap_ip[mac]
						rx_m[k] += snap_drx[sk]; tx_m[k] += snap_dtx[sk]
					}
					for (k in row_k) {
						split(row_k[k], p, "\t")
						if (p[3] == "internet") printf "%s\t%s\t%s\t%.0f\t%.0f\tinternet\n", p[1], p[2], ip_m[k], rx_m[k], tx_m[k]
						else printf "%s\t%s\t%s\t%.0f\t%.0f\n", p[1], p[2], ip_m[k], rx_m[k], tx_m[k]
					}
				}
			' "$MONTHLY" | sort -r | awk -F'\t' '{ if (!sm[$1]++) nm++; if (nm <= 12) print }' | sort
		} > "$MONTHLY.tmp.$$" && mv -f "$MONTHLY.tmp.$$" "$MONTHLY"
		# Only write schema.ver=2 if missing or not already "2" (avoids unnecessary flash writes).
		_sv_cur=""
		[ -f "$SCHEMA_VER" ] && read -r _sv_cur < "$SCHEMA_VER" 2>/dev/null || _sv_cur=""
		if [ "$_sv_cur" != "2" ]; then
			printf '2\n' > "$SCHEMA_VER.tmp.$$" && mv -f "$SCHEMA_VER.tmp.$$" "$SCHEMA_VER"
		fi
	fi

	if [ "$_urt_mode" = "usage" ]; then
		awk -F'\t' -v day="$day" -v month="$month" -v flush="$_urt_flush" -v now_ts="$now_ts" -v filter="$_urt_filter_mac" -v snap_d="${_urt_out}.snap.daily" -v daily_f="$DAILY" -v monthly_f="$MONTHLY" '
			function emit_hist(mac, target_scp, live_rx, live_tx,   cnt, i, line, a, rscp, seen_today) {
				cnt = 0; seen_today = 0
				while ((getline line < daily_f) > 0) {
					if (line ~ /^#/) continue
					split(line, a, "\t")
					rscp = (length(a) >= 5 && a[5] == "internet") ? "internet" : "all"
					if (a[2] == mac && rscp == target_scp) {
						cnt++; d[cnt] = a[1]
						if (a[1] == day) { r[cnt] = live_rx; t[cnt] = live_tx; seen_today = 1 }
						else { r[cnt] = a[3] + 0; t[cnt] = a[4] + 0 }
					}
				}
				close(daily_f)
				if (!seen_today) {
					cnt++; d[cnt] = day; r[cnt] = live_rx; t[cnt] = live_tx
				}
				printf ",\"history\":["
				for (i = cnt; i > 0 && i > cnt - 31; i--) {
					if (i < cnt) printf ","
					printf "{\"day\":\"%s\",\"rx_total\":%.0f,\"tx_total\":%.0f}", d[i], r[i], t[i]
				}
				printf "]"
			}
			function emit_monthly(mac, target_scp, pend_rx, pend_tx, live_ip,   mcnt, i, line, a, mip, rscp, seen_cur) {
				mcnt = 0; seen_cur = 0
				while ((getline line < monthly_f) > 0) {
					if (line ~ /^#/) continue
					split(line, a, "\t")
					rscp = (length(a) >= 6 && a[6] == "internet") ? "internet" : "all"
					if (a[2] == mac && rscp == target_scp) {
						mcnt++; mm[mcnt] = a[1]; mip = a[3]
						gsub(/[^0-9A-Fa-f.:]/, "", mip)
						mi[mcnt] = mip
						mr[mcnt] = a[4] + 0; mt[mcnt] = a[5] + 0
						if (a[1] == month) {
							seen_cur = 1
							if (flush + 0 == 0) { mr[mcnt] += pend_rx; mt[mcnt] += pend_tx }
						}
					}
				}
				close(monthly_f)
				if (!seen_cur && (pend_rx > 0 || pend_tx > 0)) {
					mcnt++; mm[mcnt] = month; mip = live_ip; gsub(/[^0-9A-Fa-f.:]/, "", mip)
					mi[mcnt] = mip; mr[mcnt] = pend_rx; mt[mcnt] = pend_tx
				}
				printf ",\"monthly\":["
				for (i = mcnt; i > 0 && i > mcnt - 12; i--) {
					if (i < mcnt) printf ","
					printf "{\"month\":\"%s\",\"ip\":\"%s\",\"rx_total\":%.0f,\"tx_total\":%.0f}", mm[i], mi[i], mr[i], mt[i]
				}
				printf "]"
			}
			function jesc(s,   t) { t = s; gsub(/\\/, "\\\\", t); gsub(/"/, "\\\"", t); return t }
			BEGIN {
				if (filter != "") {
					found = 0
					while ((getline < snap_d) > 0) {
						if ($1 != filter) continue
						found = 1
						wired = $7 + 0
						partial = $8 + 0
						src = ($9 != "" ? $9 : "none")
						scp = ($10 != "" ? $10 : "all")
						rsn = ($11 != "" ? ("\"" jesc($11) "\"") : "null")
						pend_r = (scp == "internet") ? ($16 + 0) : ($5 + 0)
						pend_t = (scp == "internet") ? ($17 + 0) : ($6 + 0)
						printf "{\"day\":\"%s\",\"mac\":\"%s\",\"updated_at\":%d,\"rx_total\":%.0f,\"tx_total\":%.0f,\"wired\":%s,\"partial\":%s,\"source\":\"%s\",\"scope\":\"%s\",\"accuracy_reason\":%s",
							day, filter, now_ts, $3+0, $4+0, wired ? "true" : "false", partial ? "true" : "false", jesc(src), jesc(scp), rsn
						emit_hist(filter, scp, $3 + 0, $4 + 0)
						emit_monthly(filter, scp, pend_r, pend_t, $2)
						printf "}\n"
						exit
					}
					if (!found) {
						printf "{\"day\":\"%s\",\"mac\":\"%s\",\"updated_at\":%d,\"rx_total\":null,\"tx_total\":null,\"wired\":null,\"partial\":true,\"source\":\"none\",\"scope\":\"all\",\"accuracy_reason\":\"no_counters\",\"history\":[]", day, filter, now_ts
						emit_monthly(filter, "all", 0, 0, "")
						printf "}\n"
					}
					exit
				}
				printf "{\"day\":\"%s\",\"updated_at\":%d,\"devices\":[", day, now_ts
				first = 1
				while ((getline < snap_d) > 0) {
					wired = $7 + 0
					partial = $8 + 0
					src = ($9 != "" ? $9 : "none")
					scp = ($10 != "" ? $10 : "all")
					rsn = ($11 != "" ? ("\"" jesc($11) "\"") : "null")
					if (!first) printf ","
					first = 0
					printf "{\"mac\":\"%s\",\"ip\":\"%s\",\"rx_total\":%.0f,\"tx_total\":%.0f,\"wired\":%s,\"partial\":%s,\"source\":\"%s\",\"scope\":\"%s\",\"accuracy_reason\":%s}",
						$1, jesc($2), $3+0, $4+0, wired ? "true" : "false", partial ? "true" : "false", jesc(src), jesc(scp), rsn
				}
				printf "]}\n"
			}
		'
	fi

	rm -f "$_urt_cur" "${_urt_out}.snap" "${_urt_out}.snap.daily" "${_urt_out}.ports"
}

# True while the device is associated to Wi‑Fi or talks on the LAN.
mac_online() {
	for d in $(ls /sys/class/net/br-lan/brif/); do
		iw dev "$d" station get "$1" >/dev/null 2>&1 && return 0
	done
	brctl showmacs br-lan 2>/dev/null | awk -v m="$1" 'tolower($2)==m && $3=="no" {f=1} END {exit !f}' && return 0
	ip -4 neigh show dev br-lan | awk -v m="$1" 'tolower($3)==m && $NF ~ /^(REACHABLE|DELAY|PROBE)$/ {f=1} END {exit !f}'
}

# MAC currently behind a LAN address: lease, then ARP, then reservation.
mac_of_ip() {
	m=$(awk -v ip="$1" '$3==ip {print tolower($2); exit}' /tmp/dhcp.leases 2>/dev/null)
	[ -n "$m" ] || m=$(ip -4 neigh show "$1" dev br-lan 2>/dev/null | awk '$2=="lladdr" {print tolower($3); exit}')
	if [ -z "$m" ]; then
		i=0
		while uci -q get dhcp.@host[$i] >/dev/null 2>&1; do
			if [ "$(uci -q get dhcp.@host[$i].ip)" = "$1" ]; then
				m=$(uci -q get dhcp.@host[$i].mac | awk '{print tolower($1)}'); break
			fi
			i=$((i + 1))
		done
	fi
	valid_mac "$m" && echo "$m"
}

# True if $1 matches the given /etc/shadow hash (crypt(3) via LuCI's nixio).
check_root_pw() {
	pw=$1
	hash=$2
	[ -n "$pw" ] && [ -n "$hash" ] || return 1
	printf '%s\n%s\n' "$hash" "$pw" | lua -e '
		local h=io.read("*l")
		local p=io.read("*l")
		local ok, n = pcall(require, "nixio")
		if not ok or not h or not p or n.crypt(p, h) ~= h then os.exit(1) end
	' 2>/dev/null
}

root_has_password() {
	hash=$(awk -F: '$1=="root"{print $2}' /etc/shadow)
	[ -n "$hash" ] || return 1
	case "$hash" in "!"|"*"|"!!") return 1 ;; esac
	return 0
}

is_vpn_if() {
	_dev=$1
	[ -n "$_dev" ] || return 1
	case "$_dev" in
		wan|wan6|lan|lan[0-9]*|br-*|pppoe-*|ifb*|teql*|erspan*|gretap*|ip6gre*|veth*|docker*|lo|direct|eth*|wlan*|phy*|sit*|gre*|ip6tnl*|bonding_masters|dummy*) return 1 ;;
	esac
	valid_ifname "$_dev" || return 1

	# 1. UCI configuration check (proto or peer/private_key)
	_proto=$(uci -q get "network.${_dev}.proto" 2>/dev/null)
	case "$_proto" in
		amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp) return 0 ;;
	esac
	if [ -n "$(uci -q get "network.${_dev}_peer" 2>/dev/null)" ] || [ -n "$(uci -q get "network.${_dev}.private_key" 2>/dev/null)" ]; then
		return 0
	fi

	# 2. Kernel interface characteristics (TUN/TAP driver, AmneziaWG, WireGuard).
	# Skip dynamic PPP kernel devices (pppoe-*, pptp-*, l2tp-*): those are owned by UCI sections.
	# tun_flags first: a tun device (Xray, OpenVPN) is never asked through awg/wg.
	case "$_dev" in
		pptp-*|l2tp-*) return 1 ;;
	esac
	if [ -d "/sys/class/net/$_dev" ]; then
		if [ -e "/sys/class/net/$_dev/tun_flags" ] || awg show "$_dev" >/dev/null 2>&1 || wg show "$_dev" >/dev/null 2>&1; then
			return 0
		fi
	fi

	return 1
}

# Xray: tun device names declared in /etc/xray/config.json (tun inbound "name").
xray_tun_names() {
	[ -f /etc/xray/config.json ] || return 0
	tr -d ' \t\r\n' < /etc/xray/config.json 2>/dev/null | grep -o '"name":"[A-Za-z0-9_.-]*"' | sed 's/^"name":"//; s/"$//'
}

# procd state of the Xray service: running|stopped|missing|unknown.
xray_service_state() {
	[ -x /etc/init.d/xray ] || { echo missing; return 0; }
	_xss=$(/etc/init.d/xray status 2>/dev/null | sed -n '1p')
	case "$_xss" in
		running*) echo running; return 0 ;;
		*"not running"*|inactive*|stopped*|"not found"*) echo stopped; return 0 ;;
	esac
	if pidof xray >/dev/null 2>&1; then
		echo running
		return 0
	fi
	echo unknown
}

# UCI interface that owns a vpn device: the section with that name, or the one
# whose device option points at it. Empty when none.
vpn_uci_iface() {
	_vui=$1
	[ -n "$_vui" ] || return 0
	if [ "$(uci -q get "network.$_vui" 2>/dev/null)" = "interface" ]; then
		echo "$_vui"
		return 0
	fi
	uci -q show network 2>/dev/null | awk -v d="$_vui" '
		{
			eq = index($0, "="); if (eq == 0) next
			k = substr($0, 1, eq - 1); v = substr($0, eq + 1); gsub(/\047/, "", v)
			n = split(k, p, ".")
			if (n == 3 && p[3] == "device" && v == d) { print p[2]; exit }
		}'
}

# VPN type of a device by fact: awg|wg|xray|tun|other. Xray is a tun device
# named in the Xray config, or an xray* tun device while the Xray service exists.
# Xray never gets awg/wg handshake checks.
vpn_type() {
	_vty=$1
	case "$(uci -q get "network.${_vty}.proto" 2>/dev/null)" in
		amneziawg) echo awg; return 0 ;;
		wireguard|wg) echo wg; return 0 ;;
		xray) echo xray; return 0 ;;
		pptp) echo pptp; return 0 ;;
		l2tp) echo l2tp; return 0 ;;
		openvpn|tun) echo tun; return 0 ;;
	esac
	_vty_dev=$(uci -q get "network.${_vty}.device" 2>/dev/null || true)
	if [ -n "$_vty_dev" ]; then
		for _vty_n in $(xray_tun_names); do
			[ "$_vty_n" = "$_vty_dev" ] && { echo xray; return 0; }
		done
		case "$_vty_dev" in
			xray*) [ -x /etc/init.d/xray ] && { echo xray; return 0; } ;;
		esac
	fi
	if [ -e "/sys/class/net/$_vty/tun_flags" ]; then
		for _vty_n in $(xray_tun_names); do
			[ "$_vty_n" = "$_vty" ] && { echo xray; return 0; }
		done
		case "$_vty" in
			xray*) [ -x /etc/init.d/xray ] && { echo xray; return 0; } ;;
		esac
		echo tun
		return 0
	fi
	case "$_vty" in
		pptp-*) echo pptp; return 0 ;;
		l2tp-*) echo l2tp; return 0 ;;
	esac
	if awg show "$_vty" >/dev/null 2>&1; then echo awg; return 0; fi
	if wg show "$_vty" >/dev/null 2>&1; then echo wg; return 0; fi
	echo other
}

# Resolve the Linux netdev for a VPN identifier (UCI section name or kernel netdev).
# For pptp/l2tp netifd creates pptp-<name> / l2tp-<name> reported as l3_device in ubus/ifstatus.
vpn_netdev() {
	_vnd=$1
	[ -n "$_vnd" ] || return 1
	if [ -d "/sys/class/net/$_vnd" ]; then
		echo "$_vnd"
		return 0
	fi
	_vnd_pr=$(uci -q get "network.${_vnd}.proto" 2>/dev/null)
	case "$_vnd_pr" in
		pptp|l2tp)
			_vnd_json=""
			if command -v ubus >/dev/null 2>&1; then
				_vnd_json=$(ubus call "network.interface.$_vnd" status 2>/dev/null)
			fi
			[ -z "$_vnd_json" ] && command -v ifstatus >/dev/null 2>&1 && _vnd_json=$(ifstatus "$_vnd" 2>/dev/null)
			if [ -n "$_vnd_json" ]; then
				_vnd_parsed=$(printf '%s\n' "$_vnd_json" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk -v want_pr="$_vnd_pr" '
					BEGIN { up=""; l3=""; pr=""; in_inact=0; depth=0 }
					{
						line=$0
						ob=gsub(/\{/, "{", line); cb=gsub(/\}/, "}", line)
						if (!in_inact && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) { in_inact=1; idp=depth+ob-cb }
						if (!in_inact) {
							if (depth == 1 && up == "" && $0 ~ /"up"[[:space:]]*:[[:space:]]*true/) up="true"
							if (depth == 1 && up == "" && $0 ~ /"up"[[:space:]]*:[[:space:]]*false/) up="false"
							if (depth == 1 && pr == "" && $0 ~ /"proto"[[:space:]]*:/) {
								s=$0; sub(/.*"proto"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); pr=s
							}
							if (depth == 1 && l3 == "" && $0 ~ /"l3_device"[[:space:]]*:/) {
								s=$0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3=s
							}
						}
						depth += ob - cb
						if (in_inact && depth < idp) in_inact=0
					}
					END { if (pr == "" || pr == want_pr) printf "%s|%s|%s\n", up, l3, pr }
				')
				_vnd_up=${_vnd_parsed%%|*}; _vnd_rest=${_vnd_parsed#*|}
				_vnd_l3=${_vnd_rest%%|*}; _vnd_jpr=${_vnd_rest#*|}
				if [ "$_vnd_up" = "true" ] && [ -n "$_vnd_l3" ] && valid_ifname "$_vnd_l3" && [ -d "/sys/class/net/$_vnd_l3" ]; then
					if [ "$_vnd_jpr" = "$_vnd_pr" ] || [ "${_vnd_l3#${_vnd_pr}-}" != "$_vnd_l3" ]; then
						echo "$_vnd_l3"
						return 0
					fi
				fi
				if [ "$_vnd_jpr" = "$_vnd_pr" ] && [ "$_vnd_up" = "false" ]; then
					return 1
				fi
			fi
			if [ -d "/sys/class/net/${_vnd_pr}-${_vnd}" ]; then
				echo "${_vnd_pr}-${_vnd}"
				return 0
			fi
			return 1
			;;
	esac
	_vnd_dev=$(uci -q get "network.${_vnd}.device" 2>/dev/null)
	if [ -n "$_vnd_dev" ] && valid_ifname "$_vnd_dev" && [ -d "/sys/class/net/$_vnd_dev" ]; then
		echo "$_vnd_dev"
		return 0
	fi
	return 1
}

# Read active IPv4 address for a VPN interface from ubus/ifstatus or ip addr.
vpn_if_ipv4() {
	_vii_if=$1
	_vii_kdev=$2
	_vii_pr=$(uci -q get "network.${_vii_if}.proto" 2>/dev/null)
	_vii_json=""
	if command -v ubus >/dev/null 2>&1; then
		_vii_json=$(ubus call "network.interface.$_vii_if" status 2>/dev/null)
	fi
	[ -z "$_vii_json" ] && command -v ifstatus >/dev/null 2>&1 && _vii_json=$(ifstatus "$_vii_if" 2>/dev/null)
	if [ -n "$_vii_json" ]; then
		_vii_ip=$(printf '%s\n' "$_vii_json" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk -v want_pr="$_vii_pr" '
			BEGIN { in_inact=0; in_addr=0; depth=0; ip=""; pr="" }
			{
				line=$0
				ob=gsub(/\{/, "{", line); cb=gsub(/\}/, "}", line)
				if (!in_inact && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) { in_inact=1; idp=depth+ob-cb }
				if (!in_inact) {
					if (depth == 1 && pr == "" && $0 ~ /"proto"[[:space:]]*:/) {
						s=$0; sub(/.*"proto"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); pr=s
					}
					if ($0 ~ /"ipv4-address"[[:space:]]*:[[:space:]]*\[/) in_addr=1
					if (in_addr && ip == "" && $0 ~ /"address"[[:space:]]*:/) {
						s=$0; sub(/.*"address"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); ip=s
					}
					if (in_addr && $0 ~ /\]/) in_addr=0
				}
				depth += ob - cb
				if (in_inact && depth < idp) in_inact=0
			}
			END { if (pr == "" || want_pr == "" || pr == want_pr) print ip }
		')
		if valid_ipv4 "$_vii_ip"; then
			echo "$_vii_ip"
			return 0
		fi
	fi
	if [ -n "$_vii_kdev" ]; then
		_vii_ip=$(ip -4 addr show dev "$_vii_kdev" 2>/dev/null | awk '/inet / {sub(/\/.*/, "", $2); print $2; exit}')
		valid_ipv4 "$_vii_ip" && echo "$_vii_ip"
	fi
}

# Xray reachability without handshakes or ICMP echo (Xray's tun stack answers
# ICMP Echo locally even when the remote server is unreachable).
# Returns 0 when the service is stopped, device is gone, or real TCP/HTTPS
# probes through the tun device all fail; 1 when a real TCP/HTTPS probe answers
# (or rx_bytes grows meaningfully when no probe targets are configured);
# otherwise unknown.
xray_probe() {
	_xp=$1
	_xp_svc=$(xray_service_state)
	_xp_ok_file="/tmp/pilot-xray-ok.$_xp"
	case "$_xp_svc" in
		stopped|missing) rm -f "$_xp_ok_file" 2>/dev/null || true; echo 0; return 0 ;;
	esac
	[ -d "/sys/class/net/$_xp" ] || { rm -f "$_xp_ok_file" 2>/dev/null || true; echo 0; return 0; }
	if [ "$_xp_svc" = running ]; then
		_xp_targets=$(vpn_dns_candidates "$_xp" 2>/dev/null || true)
		if [ -n "$_xp_targets" ] && command -v curl >/dev/null 2>&1; then
			for _xp_t in $_xp_targets; do
				curl --interface "$_xp" --connect-timeout 2 -m 3 -s -o /dev/null "http://${_xp_t}:53/" >/dev/null 2>&1
				case "$?" in
					0|51|52|56|60)
						: > "$_xp_ok_file" 2>/dev/null || true
						echo 1
						return 0
						;;
				esac
				curl --interface "$_xp" --connect-timeout 2 -m 3 -s -o /dev/null "https://${_xp_t}/" >/dev/null 2>&1
				case "$?" in
					0|51|52|56|60)
						: > "$_xp_ok_file" 2>/dev/null || true
						echo 1
						return 0
						;;
				esac
			done
			rm -f "$_xp_ok_file" 2>/dev/null || true
			echo 0
			return 0
		fi
	fi
	_xp_rx=$(cat "/sys/class/net/$_xp/statistics/rx_bytes" 2>/dev/null)
	case "$_xp_rx" in ""|*[!0-9]*) echo unknown; return 0 ;; esac
	_xp_file="/tmp/pilot-xray-rx.$_xp"
	_xp_prev=$(cat "$_xp_file" 2>/dev/null)
	printf '%s\n' "$_xp_rx" > "$_xp_file" 2>/dev/null || true
	case "$_xp_prev" in ""|*[!0-9]*) echo unknown; return 0 ;; esac
	if [ "$_xp_svc" = running ] && [ "$_xp_rx" -gt "$_xp_prev" ]; then
		: > "$_xp_ok_file" 2>/dev/null || true
		echo 1
	elif [ "$_xp_rx" -lt "$_xp_prev" ]; then
		rm -f "$_xp_ok_file" 2>/dev/null || true
		echo unknown
	elif [ "$_xp_svc" = running ] && [ -f "$_xp_ok_file" ]; then
		echo 1
	else
		echo unknown
	fi
}

remember_vpn() {
	_cand=$1
	[ -n "$_cand" ] || return 0
	case "$_cand" in
		wan|wan6|lan|lan[0-9]*|br-*|pppoe-*|ifb*|teql*|erspan*|gretap*|ip6gre*|veth*|docker*|lo|direct|eth*|wlan*|phy*|sit*|gre*|ip6tnl*|bonding_masters|dummy*) return 0 ;;
	esac
	if ! valid_ifname "$_cand"; then
		skip_bad_ifname "$_cand"
		return 0
	fi
	case " $_tuns " in
		*" $_cand "*) ;;
		*) _tuns="${_tuns:+$_tuns }$_cand" ;;
	esac
}

list_vpns() {
	_tuns=""
	_uci_lt="${_UCI_NET_PRELOADED:-$(uci -q show network 2>/dev/null)}"
	_saved_ifs=$IFS
	IFS='
'
	# Extract vpn sections in one awk pass over uci show network (proto, peer section, or private_key).
	# Ignore orphan *_peer sections whose base interface section no longer exists.
	for _cand in $(printf '%s\n' "$_uci_lt" | awk -F'[.=]' '
		$2 == "loopback" || $2 == "lan" || $2 == "" { next }
		$2 ~ /_peer$/ {
			base=substr($2, 1, length($2)-5)
			if (base != "") peers[base]=1
			next
		}
		$3 == "" && $4 ~ /^'\''?interface'\''?$/ { iface_exists[$2]=1; next }
		$3 == "proto" && $4 ~ /^'\''?(amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp)'\''?$/ { found[$2]=1; iface_exists[$2]=1; next }
		$3 == "private_key" { found[$2]=1; iface_exists[$2]=1; next }
		END {
			for (b in peers) if (b in iface_exists) found[b]=1
			for (k in found) print k
		}
	'); do
		remember_vpn "$_cand"
	done
	IFS=$_saved_ifs

	# Scan sysfs only for interfaces not already identified from UCI.
	for _p in /sys/class/net/*; do
		[ -e "$_p" ] || continue
		_cand="${_p##*/}"
		case "$_cand" in pptp-*|l2tp-*|pppoe-*) continue ;; esac
		case " $_tuns " in *" $_cand "*) continue ;; esac
		is_vpn_if "$_cand" && remember_vpn "$_cand"
	done

	# Add validated vpn names from state and force files
	_raw=$(sed -n '1{s/\r$//; p;}' /tmp/vpnsplit.active 2>/dev/null)
	remember_vpn "$_raw"
	_raw=$(sed -n '1{s/\r$//; p;}' /etc/vpnsplit/force 2>/dev/null)
	remember_vpn "$_raw"

	echo "$_tuns"
}

# Cheap signature of things LuCI or ip-link can change without a full UCI scan.
# Names that fail valid_ifname never enter the signature or the cached list.
vpn_cache_fingerprint() {
	_net_mtime=$(date -r /etc/config/network +%s 2>/dev/null || echo 0)
	_active=$(read_ifname_file /tmp/vpnsplit.active)
	_force=$(read_ifname_file /etc/vpnsplit/force)
	_names=""
	for _p in /sys/class/net/*; do
		[ -e "$_p" ] || continue
		_cand="${_p##*/}"
		case "$_cand" in
			wan|wan6|lan|lan[0-9]*|br-*|pppoe-*|ifb*|teql*|erspan*|gretap*|ip6gre*|veth*|docker*|lo|direct|eth*|wlan*|phy*|sit*|gre*|ip6tnl*|bonding_masters|dummy*) continue ;;
		esac
		valid_ifname "$_cand" || continue
		_names="${_names:+$_names }$_cand"
	done
	_live=""
	if [ -n "$_names" ]; then
		for _n in $(printf '%s\n' $_names | sort); do
			_live="${_live:+$_live,}$_n"
		done
	fi
	printf '%s\n' "${_net_mtime},${_active},${_force},${_live}"
}

# Cached vpn list for 3-second stats polls. A matching signature skips UCI.
# LuCI add/remove changes the signature, so the next poll rebuilds the list.
# Every cached name is passed through remember_vpn (valid_ifname).
list_vpns_cached() {
	_tc_file=/tmp/pilot-tuns.cache
	_tc_now=$(date +%s 2>/dev/null || echo 0)
	_tc_fp=$(vpn_cache_fingerprint)
	_tuns=""
	if [ -f "$_tc_file" ]; then
		IFS='|' read -r _tc_ts _tc_sig _tc_list < "$_tc_file" 2>/dev/null || true
		if [ -n "$_tc_ts" ] && [ "$_tc_sig" = "$_tc_fp" ] && [ $((_tc_now - _tc_ts)) -ge 0 ] && [ $((_tc_now - _tc_ts)) -lt 30 ] 2>/dev/null; then
			_stored=$_tc_list
			for _cand in $_tc_list; do
				remember_vpn "$_cand"
			done
			# Drop names that no longer pass valid_ifname without a UCI scan.
			if [ "$_tuns" != "$_stored" ]; then
				printf '%s|%s|%s\n' "$_tc_ts" "$_tc_fp" "$_tuns" > "${_tc_file}.$$" 2>/dev/null && mv -f "${_tc_file}.$$" "$_tc_file" 2>/dev/null || rm -f "${_tc_file}.$$" 2>/dev/null
			fi
			echo "$_tuns"
			return 0
		fi
	fi
	_tuns=$(list_vpns)
	printf '%s|%s|%s\n' "$_tc_now" "$_tc_fp" "$_tuns" > "${_tc_file}.$$" 2>/dev/null && mv -f "${_tc_file}.$$" "$_tc_file" 2>/dev/null || rm -f "${_tc_file}.$$" 2>/dev/null
	echo "$_tuns"
}

cron_running() {
	pidof crond >/dev/null 2>&1 || ps w 2>/dev/null | grep -q '[c]rond'
}

# Cron cannot run faster than a minute, so three staggered lines cover ~20 s.
ensure_probe_cron() {
	need_restart=0
	if [ ! -f "$CRON" ] || ! grep -q '# pilot-probe' "$CRON" 2>/dev/null; then
		touch "$CRON" 2>/dev/null || true
		echo '* * * * * PILOT_CLIENT=cron sh /etc/vpnsplit/pilot.sh probe # pilot-probe' >> "$CRON"
		echo '* * * * * sleep 20; PILOT_CLIENT=cron sh /etc/vpnsplit/pilot.sh probe # pilot-probe' >> "$CRON"
		echo '* * * * * sleep 40; PILOT_CLIENT=cron sh /etc/vpnsplit/pilot.sh probe # pilot-probe' >> "$CRON"
		need_restart=1
	fi
	if ! cron_running; then
		need_restart=1
	fi
	if [ "$need_restart" -eq 1 ]; then
		/etc/init.d/cron restart >/dev/null 2>&1 || /etc/init.d/cron start >/dev/null 2>&1 || true
	fi
}

# UCI name of the upstream interface. Not the literal string "wan".
wan_if_name() {
	_wan_noglob=0
	case "$-" in *f*) _wan_noglob=1 ;; esac
	set -f
	_i=0
	while _zname=$(uci -q get "firewall.@zone[$_i].name" 2>/dev/null) && [ -n "$_zname" ] && [ "$_i" -lt 32 ]; do
		if [ "$_zname" = "wan" ]; then
			for _n in $(uci -q get "firewall.@zone[$_i].network" 2>/dev/null); do
				if valid_ifname "$_n"; then
					[ "$_wan_noglob" = 0 ] && set +f
					echo "$_n"
					return 0
				fi
			done
		fi
		_i=$((_i + 1))
	done
	_saved_ifs=$IFS
	IFS='
'
	for _line in $(uci -q show network 2>/dev/null); do
		case "$_line" in
			network.*.proto=*)
				_name=${_line#network.}
				_name=${_name%%.proto=*}
				_proto=${_line#*=}
				_proto=${_proto#\'}
				_proto=${_proto%\'}
				case "$_name" in lan|loopback|wan6) continue ;; esac
				case "$_proto" in dhcp|pppoe|static|ncm|qmi|mbim)
					if valid_ifname "$_name"; then
						[ "$_wan_noglob" = 0 ] && set +f
						IFS=$_saved_ifs
						echo "$_name"
						return 0
					fi
					;;
				esac
				;;
		esac
	done
	[ "$_wan_noglob" = 0 ] && set +f
	IFS=$_saved_ifs
	return 1
}

acquire_probe_lock() {
	_i=0
	while ! mkdir "$PROBE_LOCK" 2>/dev/null; do
		# A holder that died must not make every later check say the WAN is down.
		_now=$(date +%s)
		_then=$(date -r "$PROBE_LOCK" +%s 2>/dev/null || echo "$_now")
		if [ $((_now - _then)) -gt 30 ]; then
			rm -rf "$PROBE_LOCK" 2>/dev/null || true
		fi
		_i=$((_i + 1))
		[ "$_i" -ge 8 ] && return 1
		sleep 1
	done
	echo "$$" > "$PROBE_LOCK/pid" 2>/dev/null || true
	return 0
}

release_probe_lock() {
	_owner=$(cat "$PROBE_LOCK/pid" 2>/dev/null || true)
	if [ -z "$_owner" ] || [ "$_owner" = "$$" ]; then
		rm -rf "$PROBE_LOCK" 2>/dev/null || true
	fi
}

# Parse ifstatus JSON using awk (no jq on minimal OpenWrt).
# Prints: up|l3_device|nexthop|ipv4_addr|dns1 dns2 ...
wan_ifstatus() {
	_if=$(wan_if_name) || _if=""
	if [ -n "$_if" ]; then
		_ifjson=$(ifstatus "$_if" 2>/dev/null)
		if printf '%s\n' "$_ifjson" | grep -q '"up"'; then
			printf '%s\n' "$_ifjson" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk '
			BEGIN { up=0; dev=""; l3=""; gw=""; ip=""; dns=""; in_addr=0; in_route=0; in_dns=0; in_inactive=0; inactive_depth=0; depth=0; cur_gw=""; cur_target="" }
			{
				line = $0
				open_br = gsub(/\{/, "{", line)
				close_br = gsub(/\}/, "}", line)
				if (!in_inactive && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) {
					in_inactive = 1
					inactive_depth = depth + open_br - close_br
				}
				if (!in_inactive) {
					if (depth == 1 && $0 ~ /"up"[[:space:]]*:[[:space:]]*true/) up=1
					if (depth == 1 && $0 ~ /"l3_device"[[:space:]]*:/) {
						s=$0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3=s
					}
					if (depth == 1 && $0 ~ /"device"[[:space:]]*:/) {
						s=$0; sub(/.*"device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); dev=s
					}
					if ($0 ~ /"ipv4-address"[[:space:]]*:[[:space:]]*\[/) in_addr=1
					if (in_addr && $0 ~ /"address"[[:space:]]*:/) {
						s=$0; sub(/.*"address"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s)
						if (ip == "") ip=s
					}
					if (in_addr && $0 ~ /\]/) in_addr=0

					if ($0 ~ /"route"[[:space:]]*:[[:space:]]*\[/) { in_route=1; cur_gw=""; cur_target="" }
					if (in_route && $0 ~ /"target"[[:space:]]*:[[:space:]]*"0\.0\.0\.0"/) cur_target="0.0.0.0"
					if (in_route && $0 ~ /"nexthop"[[:space:]]*:/) {
						s=$0; sub(/.*"nexthop"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s)
						cur_gw=s
					}
					if (in_route && close_br > 0) {
						if (cur_gw != "" && (gw == "" || cur_target == "0.0.0.0")) gw=cur_gw
						cur_gw=""; cur_target=""
					}
					if (in_route && $0 ~ /\]/) { in_route=0; cur_gw=""; cur_target="" }

					if ($0 ~ /"dns-server"[[:space:]]*:[[:space:]]*\[/) in_dns=1
					else if (in_dns) {
						if ($0 ~ /\]/) in_dns=0
						else if ($0 ~ /"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/) {
							s=$0; sub(/[^"]*"/, "", s); sub(/".*/, "", s)
							dns = (dns == "" ? s : dns " " s)
						}
					}
				}
				depth += open_br - close_br
				if (in_inactive && depth < inactive_depth) {
					in_inactive = 0
				}
			}
			END {
				if (l3 == "") l3 = dev
				printf "%d|%s|%s|%s|%s\n", up, l3, gw, ip, dns
			}'
			return 0
		fi
	fi
	_tuns=$(list_vpns)
	_route=$( (ip -4 route show 0.0.0.0/0 table main 2>/dev/null; ip route show table main 2>/dev/null; ip route show 2>/dev/null) | awk -v tuns=" $_tuns " '
	/^default|^0\.0\.0\.0\/0/ {
		dev = ""; gw = ""; ip = ""
		for (i = 1; i <= NF; i++) {
			if ($i == "dev" && i < NF) dev = $(i + 1)
			if ($i == "via" && i < NF) gw = $(i + 1)
			if ($i == "src" && i < NF) ip = $(i + 1)
		}
		if (dev != "" && (tuns == "" || index(tuns, " " dev " ") == 0)) {
			print dev, gw, ip
			exit
		}
	}')
	if [ -n "$_route" ]; then
		read -r _rdev _rgw _rip <<EOF
$_route
EOF
		if valid_ifname "$_rdev"; then
			valid_ipv4 "$_rgw" || _rgw=""
			valid_ipv4 "$_rip" || _rip=""
			[ -z "$_rip" ] && _rip=$(ip -4 addr show dev "$_rdev" 2>/dev/null | awk '/inet / {sub(/\/.*/, "", $2); print $2; exit}')
			valid_ipv4 "$_rip" || _rip=""
			echo "route|$_rdev|$_rgw|$_rip|"
			return 0
		fi
	fi
	echo "unknown||||"
}

# Provider DNS from WAN interface (5th field of wan_ifstatus) or UCI fallback.
wan_dns() {
	_w=$(wan_ifstatus 2>/dev/null)
	_r=${_w#*|}; _r=${_r#*|}; _r=${_r#*|}; _wdns=${_r#*|}
	_res=""
	for _ip in $_wdns; do
		if valid_ipv4 "$_ip"; then
			case " $_res " in
				*" $_ip "*) ;;
				*) _res="${_res:+$_res }$_ip" ;;
			esac
		fi
	done
	if [ -z "$_res" ]; then
		_wif=$(wan_if_name 2>/dev/null)
		[ -z "$_wif" ] && _wif="wan"
		for _ip in $(uci -q get "network.${_wif}.dns" 2>/dev/null); do
			if valid_ipv4 "$_ip"; then
				case " $_res " in
					*" $_ip "*) ;;
					*) _res="${_res:+$_res }$_ip" ;;
				esac
			fi
		done
	fi
	printf '%s\n' "$_res"
	[ -n "$_res" ] && return 0 || return 1
}

user_dns_list() {
	_udns=""
	for _tok in $(uci -q get network.wan.dns 2>/dev/null) $(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null); do
		_ip=${_tok##*/}
		_ip=${_ip%%#*}
		valid_ipv4 "$_ip" && _udns="$_udns $_ip"
	done
	if [ -f "$DNS_CONF" ]; then
		_ru=$(sed -n 's/^RU_DNS="\([^"]*\)".*/\1/p' "$DNS_CONF" | head -1)
		_gl=$(sed -n 's/^GLOBAL_DNS="\([^"]*\)".*/\1/p' "$DNS_CONF" | head -1)
		for _ip in $_ru $_gl; do
			valid_ipv4 "$_ip" && _udns="$_udns $_ip"
		done
	fi
	echo "$_udns"
}

# One lost reply is not a dead link. Stop when the first of two pings is answered.
wan_ping() {
	ping -c 1 -W 1 -I "$1" "$2" >/dev/null 2>&1 && return 0
	ping -c 1 -W 1 -I "$1" "$2" >/dev/null 2>&1
}

# Probe WAN connectivity strictly through WAN interface (-I $wan_dev).
# Output: probe_ru|probe_ru_addr|probe_gw|wan_state|wan_dev|wan_gw
probe_wan() {
	if ! acquire_probe_lock; then
		return 1
	fi
	_out=$(probe_wan_unlocked)
	release_probe_lock
	printf '%s\n' "$_out"
}

probe_wan_unlocked() {
	_w=$(wan_ifstatus)
	w_up=${_w%%|*}; _r=${_w#*|}
	w_dev=${_r%%|*}; _r=${_r#*|}
	w_gw=${_r%%|*}; _r=${_r#*|}
	w_ip=${_r%%|*}; w_dns=${_r#*|}

	if [ "$w_up" = "0" ] || { [ "$w_up" = "1" ] && ! valid_ipv4 "$w_ip"; }; then
		echo "0||0|down|$w_dev|$w_gw"
		return 0
	fi

	if [ "$w_up" = "unknown" ] || [ -z "$w_dev" ]; then
		echo "0||0|unknown|$w_dev|$w_gw"
		return 0
	fi

	gw_ok=0
	if valid_ipv4 "$w_gw"; then
		case "$w_gw" in
			0.*|127.*) ;;
			*)
				if wan_ping "$w_dev" "$w_gw"; then
					gw_ok=1
				fi
				;;
		esac
	fi

	cands=""
	_ncand=0
	for _ip in $w_dns $(user_dns_list); do
		valid_ipv4 "$_ip" || continue
		[ "$_ip" = "$w_gw" ] && continue
		[ "$_ip" = "$w_ip" ] && continue
		case "$_ip" in 127.*|0.*) continue ;; esac
		case " $cands " in *" $_ip "*) continue ;; esac
		cands="$cands $_ip"
		_ncand=$((_ncand + 1))
		[ "$_ncand" -ge "$PROBE_MAX_TARGETS" ] && break
	done

	ext_ok=0
	ext_addr=""
	first_cand=""
	for _ip in $cands; do
		[ -z "$first_cand" ] && first_cand="$_ip"
		if wan_ping "$w_dev" "$_ip"; then
			ext_ok=1
			ext_addr="$_ip"
			break
		fi
	done

	if [ "$ext_ok" -eq 1 ]; then
		wan_state="ok"
	else
		if [ "$gw_ok" -eq 1 ]; then
			wan_state="isp_only"
			ext_addr="$first_cand"
		else
			wan_state="no_isp"
			ext_addr="${w_gw:-$first_cand}"
		fi
	fi
	echo "$ext_ok|$ext_addr|$gw_ok|$wan_state|$w_dev|$w_gw"
}

run_probe() {
	prefix_restore_rules || true
	reconcile_dnsmasq_nftset
	dev=$(read_ifname_file /tmp/vpnsplit.active)
	now=$(date +%s)
	w_res=$(probe_wan) || return 0
	ru=${w_res%%|*}; _r=${w_res#*|}
	ru_addr=${_r%%|*}; _r=${_r#*|}
	gw_ok=${_r%%|*}; _r=${_r#*|}
	wan_state=${_r%%|*}; _r=${_r#*|}
	w_dev=${_r%%|*}; w_gw=${_r#*|}

	tuns=$(list_vpns)
	tun=""; tok=""
	any_alive=0
	any_unknown=0
	answering_tun=""
	per_tun_lines=""
	for d in $tuns; do
		_p_type=$(vpn_type "$d")
		_p_kdev=$(vpn_netdev "$d" 2>/dev/null || true)
		if [ -n "$_p_kdev" ] && [ -d "/sys/class/net/$_p_kdev" ] && [ "$_p_type" = xray ]; then
			p_ok=$(xray_probe "$_p_kdev")
			if [ "$p_ok" = unknown ]; then
				any_unknown=1
				per_tun_lines="${per_tun_lines}probe_${d}=unknown
probe_${d}_ok=unknown
${d}_probe=unknown
"
			else
				if [ "$p_ok" = 1 ]; then
					any_alive=1
					[ -z "$answering_tun" ] && answering_tun="$d"
				fi
				per_tun_lines="${per_tun_lines}probe_${d}=${p_ok}
probe_${d}_ok=${p_ok}
"
			fi
			if [ "$dev" = "$d" ]; then
				tun="$d"; tok="$p_ok"
			elif [ -z "$tun" ]; then
				tun="$d"; tok="$p_ok"
			fi
			continue
		fi
		if [ -n "$_p_kdev" ] && [ -d "/sys/class/net/$_p_kdev" ]; then
			p_count=1
			if [ "$_p_type" = awg ] || [ "$_p_type" = wg ]; then
				hs=$(awg show "$_p_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
				if [ -z "$hs" ] || [ "$hs" -eq 0 ] 2>/dev/null; then
					hs=$(wg show "$_p_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
				fi
				# Probe every present vpn, not only those with a fresh handshake.
				# An idle vpn has no handshake until traffic flows; the ping is that
				# traffic. With a stale handshake the first packet only starts the
				# handshake, so allow a second one.
				if [ -z "$hs" ] || [ "$hs" -le 0 ] 2>/dev/null || [ $((now - hs)) -ge "$HANDSHAKE_MAX_AGE" ]; then
					p_count=2
				fi
			fi
			t_targets=$(vpn_dns_candidates "$d" 2>/dev/null || true)
			if [ -z "$t_targets" ]; then
				any_unknown=1
				per_tun_lines="${per_tun_lines}probe_${d}=unknown
probe_${d}_ok=unknown
${d}_probe=unknown
"
				if [ "$dev" = "$d" ]; then
					tun="$d"; tok="unknown"
				elif [ -z "$tun" ]; then
					tun="$d"; tok="unknown"
				fi
				continue
			fi
			p_ok=0
			for t_target in $t_targets; do
				if ping -c "$p_count" -W 2 -I "$_p_kdev" "$t_target" >/dev/null 2>&1; then
					p_ok=1
					break
				fi
			done
			if [ "$p_ok" -eq 1 ]; then
				any_alive=1
				[ -z "$answering_tun" ] && answering_tun="$d"
			fi
			per_tun_lines="${per_tun_lines}probe_${d}=${p_ok}
probe_${d}_ok=${p_ok}
"
			if [ "$dev" = "$d" ]; then
				tun="$d"; tok="$p_ok"
			elif [ -z "$tun" ]; then
				tun="$d"; tok="$p_ok"
			fi
		fi
	done
	tmp="${PROBE_FILE}.$$"
	{
		echo "probe_ru=$ru"
		echo "probe_ru_addr=$ru_addr"
		echo "probe_gw=$gw_ok"
		echo "wan_state=$wan_state"
		echo "wan_dev=$w_dev"
		echo "wan_gw=$w_gw"
		echo "probe_vpn=$tun"
		echo "probe_vpn_ok=$tok"
		printf '%s' "$per_tun_lines"
	} > "$tmp" && mv "$tmp" "$PROBE_FILE"
	# Restore /tmp/vpnsplit.active when missing or empty: live VPN, else direct.
	if [ -z "$dev" ]; then
		_rp_forced=$(read_ifname_file /etc/vpnsplit/force)
		_rp_new=""
		case "$_rp_forced" in
			wan|direct) _rp_new="$_rp_forced" ;;
			*)
				if [ -n "$_rp_forced" ]; then
					case " $tuns " in *" $_rp_forced "*) _rp_new="$_rp_forced" ;; esac
				fi
				;;
		esac
		if [ -z "$_rp_new" ]; then
			if [ -n "$answering_tun" ]; then
				_rp_new="$answering_tun"
			elif [ "${any_unknown:-0}" = 1 ]; then
				for _rp_t in $tuns; do
					if vpn_has_fresh_handshake "$_rp_t"; then
						_rp_new="$_rp_t"
						break
					fi
				done
			fi
			if [ -z "$_rp_new" ] && [ -f "$FULL_NFT" ] && [ -n "$tuns" ]; then
				for _rp_t in $tuns; do
					_rp_kd=$(vpn_netdev "$_rp_t" 2>/dev/null || true)
					[ -n "$_rp_kd" ] && [ -d "/sys/class/net/$_rp_kd" ] && { _rp_new="$_rp_t"; break; }
				done
				[ -n "$_rp_new" ] || _rp_new=${tuns%% *}
			fi
		fi
		[ -n "$_rp_new" ] || _rp_new="direct"
		echo "$_rp_new" > /tmp/vpnsplit.active
		dev="$_rp_new"
		if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
			/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; return 1; }
		fi
		if [ -x /etc/vpnsplit/dns-mode.sh ] && [ ! -f "$FULL_NFT" ]; then
			case "$dev" in
				wan|direct) /etc/vpnsplit/dns-mode.sh direct >/dev/null || { echo "dns-mode.sh failed" >&2; return 1; } ;;
				*) /etc/vpnsplit/dns-mode.sh tunnel >/dev/null || { echo "dns-mode.sh failed" >&2; return 1; } ;;
			esac
		fi
		sync_zapret "$dev"
	fi
	# Automatic failover to provider when all vpns stop in auto mode,
	# and automatic failback when an active vpn answers again.
	# Unknown is not down: do not fail over when a present vpn has no probe targets.
	if [ -z "$(read_ifname_file /etc/vpnsplit/force)" ] && [ ! -f "$FULL_NFT" ]; then
		if [ "${any_alive:-0}" -eq 0 ] && [ "${any_unknown:-0}" -eq 0 ]; then
			case "$dev" in
				wan|direct|"") ;;
				*)
					echo "direct" > /tmp/vpnsplit.active
					if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
						/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; return 1; }
					fi
					if [ -x /etc/vpnsplit/dns-mode.sh ]; then
						/etc/vpnsplit/dns-mode.sh direct force >/dev/null || { echo "dns-mode.sh failed" >&2; return 1; }
					fi
					sync_zapret direct
					drop_lan_flows
					;;
			esac
		elif [ "$dev" = direct ] || [ "$dev" = wan ]; then
			if [ -n "$answering_tun" ]; then
				echo "$answering_tun" > /tmp/vpnsplit.active
				if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
					/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; return 1; }
				fi
				if [ -x /etc/vpnsplit/dns-mode.sh ]; then
					/etc/vpnsplit/dns-mode.sh tunnel force >/dev/null || { echo "dns-mode.sh failed" >&2; return 1; }
				fi
				sync_zapret "$answering_tun"
				drop_lan_flows
			fi
		fi
	fi
}

# LAN port-53 hijack is a firewall redirect, not the old nftables file.
# It counts only from lan, on port 53, landing on the router itself.
# A forward to some other host is left untouched.
dns53_port() {
	for _p in $1; do
		case "$_p" in
			53|53-53) return 0 ;;
		esac
	done
	return 1
}

dns53_local_dest() {
	[ -n "$1" ] || return 0
	_own="$(uci -q get network.lan.ipaddr) $(uci -q get network.lan.ip6addr)"
	for _dip in $1; do
		_dip=${_dip%%/*}
		_hit=0
		for _cand in $_own; do
			_cand=${_cand%%/*}
			[ "$_cand" = "$_dip" ] && _hit=1 && break
		done
		[ "$_hit" = 1 ] || return 1
	done
	return 0
}

dns53_each() {
	_i=0
	while uci -q get "firewall.@redirect[$_i]" >/dev/null 2>&1; do
		_src=$(uci -q get "firewall.@redirect[$_i].src")
		_sport=$(uci -q get "firewall.@redirect[$_i].src_dport")
		_dport=$(uci -q get "firewall.@redirect[$_i].dest_port")
		_dip=$(uci -q get "firewall.@redirect[$_i].dest_ip")
		_tgt=$(uci -q get "firewall.@redirect[$_i].target")
		_lan=0
		for _z in $_src; do
			[ "$_z" = lan ] && _lan=1
		done
		_port_ok=0
		if dns53_port "$_sport"; then
			if [ -z "$_dport" ] || dns53_port "$_dport"; then
				_port_ok=1
			fi
		fi
		_tgt_ok=0
		case "$_tgt" in
			""|DNAT|dnat|REDIRECT|redirect) _tgt_ok=1 ;;
		esac
		if [ "$_lan" = 1 ] && [ "$_port_ok" = 1 ] && [ "$_tgt_ok" = 1 ] && dns53_local_dest "$_dip"; then
			echo "$_i"
		fi
		_i=$((_i + 1))
	done
}

dns53_is_on() {
	_en=$(uci -q get "firewall.@redirect[$1].enabled")
	case "$_en" in
		0|no|off|false|disabled) return 1 ;;
	esac
	return 0
}

dns53_active() {
	_on=0
	for _idx in $(dns53_each); do
		if dns53_is_on "$_idx"; then
			_on=1
			break
		fi
	done
	echo "$_on"
}

dns53_section_ok() {
	case "$1" in
		""|*[!A-Za-z0-9_]*) return 1 ;;
	esac
	return 0
}

dns53_create_one() {
	_pref=$1
	_family=$2
	_title=$3
	if uci -q get "firewall.$_pref" >/dev/null 2>&1; then
		_id=$(uci add firewall redirect) || return 1
	else
		_id=$_pref
		uci set "firewall.$_id=redirect" || return 1
	fi
	dns53_section_ok "$_id" || { echo "bad firewall section id" >&2; return 1; }
	uci_set_safe "firewall.$_id.name" "$_title" || return 1
	uci set "firewall.$_id.src=lan" || return 1
	uci_set_safe "firewall.$_id.proto" "tcp udp" || return 1
	uci set "firewall.$_id.src_dport=53" || return 1
	uci set "firewall.$_id.dest_port=53" || return 1
	uci set "firewall.$_id.target=DNAT" || return 1
	uci set "firewall.$_id.family=$_family" || return 1
	uci set "firewall.$_id.enabled=1" || return 1
}

dns53_ensure() {
	_n=0
	for _idx in $(dns53_each); do
		uci set "firewall.@redirect[$_idx].enabled=1" || return 1
		_n=$((_n + 1))
	done
	if [ "$_n" -eq 0 ]; then
		dns53_create_one dnshijack ipv4 Intercept-DNS || return 1
		dns53_create_one dnshijack6 ipv6 Intercept-DNS6 || return 1
	fi
}

dns53_disable() {
	for _idx in $(dns53_each); do
		uci set "firewall.@redirect[$_idx].enabled=0" || return 1
	done
}

dns53_apply() {
	uci commit firewall || { echo "could not commit firewall" >&2; return 1; }
	rm -f /etc/nftables.d/34-pilot-dns53.nft 2>/dev/null || true
	fw4 reload </dev/null >/dev/null 2>&1 || { echo "fw4 reload failed" >&2; return 1; }
}

# Drop CR, tab, and newline so a row stays one line.
iface_clean() {
	case "$1" in
		*"	"*|*"
"*|*"$(printf '\r')"*)
			_c_tab=$(printf '\t')
			_c_cr=$(printf '\r')
			printf '%s' "$1" | tr -d "${_c_tab}${_c_cr}" | tr -d '
'
			;;
		*)
			printf '%s' "$1"
			;;
	esac
}

trigger_config_change() {
	_tcc_pkg="$1"
	if command -v ubus >/dev/null 2>&1; then
		ubus call service event "{\"type\":\"config.change\",\"data\":{\"package\":\"$_tcc_pkg\"}}" >/dev/null 2>&1 || return 1
		return 0
	fi
	case "$_tcc_pkg" in
		network) /etc/init.d/network reload >/dev/null 2>&1 || return 1 ;;
		firewall) fw4 reload >/dev/null 2>&1 || return 1 ;;
		*) return 1 ;;
	esac
	return 0
}

iface_state_line() {
	if [ -n "${IFACE_TS:-}" ]; then
		_ts=$IFACE_TS
	else
		_ts=$(date +%s 2>/dev/null || echo 0)
	fi
	_proto=$(iface_clean "$_proto")
	_enabled=$(iface_clean "$_enabled")
	_ipaddr=$(iface_clean "$_ipaddr")
	_netmask=$(iface_clean "$_netmask")
	_gateway=$(iface_clean "$_gateway")
	_broadcast=$(iface_clean "$_broadcast")
	_dns=$(iface_clean "$_dns")
	_zone=$(iface_clean "$_zone")
	_mtu=$(iface_clean "$_mtu")
	_metric=$(iface_clean "$_metric")
	_macaddr=$(iface_clean "$_macaddr")
	_mssfix=$(iface_clean "$_mssfix")
	_reqprefix=$(iface_clean "$_reqprefix")
	_ip6addr=$(iface_clean "$_ip6addr")
	_ip6gw=$(iface_clean "$_ip6gw")
	_ip6prefix=$(iface_clean "$_ip6prefix")
	_username=$(iface_clean "$_username")
	_tab=$(printf '\t')
	printf 'name=%s%sts=%s%sproto=%s%senabled=%s%sipaddr=%s%snetmask=%s%sgateway=%s%sbroadcast=%s%sdns=%s%szone=%s%smtu=%s%smetric=%s%smacaddr=%s%smssfix=%s%sreqprefix=%s%sip6addr=%s%sip6gw=%s%sip6prefix=%s%susername=%s\n' \
		"$_name" "$_tab" "$_ts" "$_tab" "$_proto" "$_tab" "$_enabled" "$_tab" "$_ipaddr" "$_tab" "$_netmask" "$_tab" "$_gateway" "$_tab" "$_broadcast" "$_tab" "$_dns" "$_tab" "$_zone" "$_tab" "$_mtu" "$_tab" "$_metric" "$_tab" "$_macaddr" "$_tab" "$_mssfix" "$_tab" "$_reqprefix" "$_tab" "$_ip6addr" "$_tab" "$_ip6gw" "$_tab" "$_ip6prefix" "$_tab" "$_username"
}

# Editor fields for one port, from UCI. No ifstatus: that blocks while netifd reloads.
iface_state_load_uci() {
	_net_one=$(uci -q show "network.$_name" 2>/dev/null)
	_fw_all=$(uci -q show firewall 2>/dev/null)
	_parsed=$(printf '%s\n' "$_net_one" "$_fw_all" | awk -v target="$_name" '
		function clean(s) {
			gsub(/\r|\t|\037/, "", s)
			gsub(/\047 \047/, " ", s)
			if (substr(s, 1, 1) == "\047") s = substr(s, 2)
			if (substr(s, length(s), 1) == "\047") s = substr(s, 1, length(s) - 1)
			return s
		}
		{
			eq = index($0, "=")
			if (eq == 0) next
			k = substr($0, 1, eq - 1)
			v = clean(substr($0, eq + 1))
			if (index(k, "network." target ".") == 1) {
				opt = substr(k, length("network." target ".") + 1)
				if (opt in net && net[opt] != "") net[opt] = net[opt] " " v
				else net[opt] = v
			} else if (index(k, "firewall.") == 1) {
				rest = substr(k, 10)
				dot = index(rest, ".")
				if (dot > 0) {
					sec = substr(rest, 1, dot - 1)
					opt = substr(rest, dot + 1)
					if (!(sec in fw_seen)) { fw_seen[sec] = 1; fw_order[++fw_n] = sec }
					if (opt == "name") fw_name[sec] = v
					else if (opt == "network") fw_net[sec] = (fw_net[sec] != "" ? fw_net[sec] " " v : v)
					else if (opt == "proto") fw_proto[sec] = v
					else if (opt == "target") fw_target[sec] = v
				}
			}
		}
		END {
			proto = (net["proto"] != "") ? net["proto"] : "none"
			enabled = (net["disabled"] == "1" || net["enabled"] == "0") ? "0" : "1"
			dns = net["dns"]; gsub(/[ \t]+/, ",", dns)
			zone = net["zone"]
			if (zone == "") {
				for (i = 1; i <= fw_n; i++) {
					sec = fw_order[i]
					if (fw_name[sec] == "") continue
					n = split(fw_net[sec], arr, /[ \t]+/)
					for (j = 1; j <= n; j++) {
						if (arr[j] == target) { zone = fw_name[sec]; break }
					}
					if (zone != "") break
				}
			}
			printf "%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n", \
				proto, enabled, net["ipaddr"], net["netmask"], net["gateway"], net["broadcast"], \
				dns, zone, net["mtu"], net["metric"], net["macaddr"], net["mssfix"], \
				net["reqprefix"], net["ip6addr"], net["ip6gw"], net["ip6prefix"], net["username"]
		}
	')
	_sep=$(printf '\037')
	IFS=$_sep read -r _proto _enabled _ipaddr _netmask _gateway _broadcast _dns _zone _mtu _metric _macaddr _mssfix _reqprefix _ip6addr _ip6gw _ip6prefix _username <<EOF
$_parsed
EOF
	[ -n "$_proto" ] || _proto=none
	[ -n "$_enabled" ] || _enabled=1
}

iface_state_assign() {
	case "$2" in
		*"$(printf '\t')"*) echo "bad value" >&2; return 1 ;;
	esac
	case "$1" in
		proto|enabled|ipaddr|netmask|gateway|broadcast|dns|zone|mtu|metric|macaddr|mssfix|reqprefix|ip6addr|ip6gw|ip6prefix|username) ;;
		*) echo "bad key: $1" >&2; return 1 ;;
	esac
	case "$1" in
		enabled)
			case "$2" in
				""|0|1) ;;
				*) echo "bad enabled: $2" >&2; return 1 ;;
			esac
			;;
	esac
	case "$1" in
		proto) _proto=$2 ;;
		enabled) _enabled=$2 ;;
		ipaddr) _ipaddr=$2 ;;
		netmask) _netmask=$2 ;;
		gateway) _gateway=$2 ;;
		broadcast) _broadcast=$2 ;;
		dns) _dns=$(printf '%s' "$2" | tr ' ' ',') ;;
		zone) _zone=$2 ;;
		mtu) _mtu=$2 ;;
		metric) _metric=$2 ;;
		macaddr) _macaddr=$2 ;;
		mssfix) _mssfix=$2 ;;
		reqprefix) _reqprefix=$2 ;;
		ip6addr) _ip6addr=$2 ;;
		ip6gw) _ip6gw=$2 ;;
		ip6prefix) _ip6prefix=$2 ;;
		username) _username=$2 ;;
	esac
}

# Replace one port's row in IFACE_FILE. Other rows are copied through.
# A failed write leaves the previous file in place.
iface_state_replace() {
	_router=$1
	_name=$2
	case "$_router" in
		""|*[[:space:]]*) echo "bad router" >&2; return 1 ;;
	esac
	if ! valid_ifname "$_name"; then
		echo "bad interface name" >&2
		return 1
	fi
	_proto=""; _enabled=""; _ipaddr=""; _netmask=""; _gateway=""; _broadcast=""
	_dns=""; _zone=""; _mtu=""; _metric=""; _macaddr=""; _mssfix=""
	_reqprefix=""; _ip6addr=""; _ip6gw=""; _ip6prefix=""; _username=""
	_got=0
	while IFS= read -r _line || [ -n "$_line" ]; do
		_line=$(printf '%s' "$_line" | tr -d '\r')
		[ -z "$_line" ] && continue
		_got=1
		case "$_line" in
			*=*) ;;
			*) echo "bad input" >&2; return 1 ;;
		esac
		_k=${_line%%=*}
		_v=${_line#*=}
		# The port comes from the command, not from the row body.
		case "$_k" in
			name|ts|password) continue ;;
		esac
		iface_state_assign "$_k" "$_v" || return 1
	done
	if [ "$_got" -eq 0 ]; then
		iface_state_load_uci
	fi
	unset IFACE_TS
	_line_out=$(iface_state_line)
	if [ -f "$IFACE_FILE" ] && [ ! -r "$IFACE_FILE" ]; then
		echo "state file unreadable" >&2
		return 1
	fi
	_tmp="${IFACE_FILE}.$$"
	_tab=$(printf '\t')
	{
		if [ -f "$IFACE_FILE" ]; then
			while IFS= read -r _row || [ -n "$_row" ]; do
				[ -z "$_row" ] && continue
				case "$_row" in
					"name=${_name}"|"name=${_name}${_tab}"*) continue ;;
				esac
				printf '%s\n' "$_row"
			done < "$IFACE_FILE"
		fi
		printf '%s\n' "$_line_out"
	} > "$_tmp" && mv "$_tmp" "$IFACE_FILE" || { rm -f "$_tmp"; return 1; }
}

# Refresh IFACE_FILE for all UCI network interfaces with the current timestamp.
iface_state_refresh_all() {
	_ifaces=""
	for _line in $(uci -q show network 2>/dev/null | tr -d "'" | grep '=interface$' | cut -d. -f2 | cut -d= -f1); do
		valid_ifname "$_line" || continue
		case " $_ifaces " in *" $_line "*) ;; *) _ifaces="${_ifaces:+$_ifaces }$_line" ;; esac
	done
	[ -z "$_ifaces" ] && return 0
	_tmp="${IFACE_FILE}.$$"
	unset IFACE_TS
	: > "$_tmp" 2>/dev/null || return 0
	for _name in $_ifaces; do
		iface_state_load_uci
		iface_state_line >> "$_tmp"
	done
	mv -f "$_tmp" "$IFACE_FILE" 2>/dev/null || rm -f "$_tmp"
}

# Copy a directory into the Safe Apply snapshot, or mark it absent.
_rules_snap_tree() {
	_st_src=$1
	_st_dst=$2
	_st_noglob=0
	case "$-" in *f*) _st_noglob=1 ;; esac
	set +f
	rm -rf "$_st_dst" "${_st_dst}.absent"
	if [ -d "$_st_src" ]; then
		mkdir -p "$_st_dst"
		chmod 700 "$_st_dst" 2>/dev/null || true
		for _st_one in "$_st_src"/*; do
			[ -e "$_st_one" ] || continue
			cp -R "$_st_one" "$_st_dst"/
		done
		chmod 600 "$_st_dst"/* 2>/dev/null || true
	else
		: > "${_st_dst}.absent"
		chmod 600 "${_st_dst}.absent" 2>/dev/null || true
	fi
	[ "$_st_noglob" = 1 ] && set -f || set +f
}

_rules_snap_name_confs() {
	_sn_dst=$1
	_sn_noglob=0
	case "$-" in *f*) _sn_noglob=1 ;; esac
	set +f
	rm -rf "$_sn_dst"
	mkdir -p "$_sn_dst"
	chmod 700 "$_sn_dst" 2>/dev/null || true
	_sn_cdir=$(dnsmasq_confdir)
	for _sn_one in "${_sn_cdir}"/pilot-name-*.conf; do
		[ -f "$_sn_one" ] || continue
		cp -R "$_sn_one" "$_sn_dst"/
	done
	chmod 600 "$_sn_dst"/* 2>/dev/null || true
	[ "$_sn_noglob" = 1 ] && set -f || set +f
}

_rules_drop_prefix_meta() {
	_dm_meta=$1
	[ -f "$_dm_meta" ] || return 0
	_dm_set=$(sed -n 's/^set=//p' "$_dm_meta" | head -n 1)
	[ -n "$_dm_set" ] || return 0
	prefix_drop_set_rules "$_dm_set"
	nft delete set inet fw4 "$_dm_set" >/dev/null 2>&1 || true
}

# Put prefix files, name files, and their dnsmasq confs back to the snapshot.
# A list added after arm is deleted, including its nft set.
_rules_restore_lists() {
	_rl_safe=$1
	[ -f "$_rl_safe/side.lists" ] || return 0
	_rl_noglob=0
	case "$-" in *f*) _rl_noglob=1 ;; esac
	set +f
	_rl_live=/etc/vpnsplit/prefix-files
	_rl_snap="$_rl_safe/side.prefix-files"
	_rl_locked=0
	if [ -f "${_rl_snap}.absent" ] || [ -d "$_rl_snap" ]; then
		if acquire_prefix_lock 10; then
			_rl_locked=1
		fi
	fi
	_rl_pf_restored=0
	if [ -f "${_rl_snap}.absent" ]; then
		if [ -d "$_rl_live" ]; then
			for _rl_meta in "$_rl_live"/*.meta; do
				[ -f "$_rl_meta" ] || continue
				_rules_drop_prefix_meta "$_rl_meta"
			done
			rm -rf "$_rl_live"
		fi
	elif [ -d "$_rl_snap" ]; then
		mkdir -p "$_rl_live"
		for _rl_meta in "$_rl_live"/*.meta; do
			[ -f "$_rl_meta" ] || continue
			_rl_base=${_rl_meta##*/}
			_rl_name=${_rl_base%.meta}
			if [ ! -f "$_rl_snap/$_rl_base" ] || ! cmp -s "$_rl_live/$_rl_name" "$_rl_snap/$_rl_name" || ! cmp -s "$_rl_meta" "$_rl_snap/$_rl_base"; then
				_rules_drop_prefix_meta "$_rl_meta"
				rm -f "$_rl_live/$_rl_name" "$_rl_meta"
			fi
		done
		for _rl_meta in "$_rl_snap"/*.meta; do
			[ -f "$_rl_meta" ] || continue
			_rl_base=${_rl_meta##*/}
			_rl_name=${_rl_base%.meta}
			if [ ! -f "$_rl_live/$_rl_name" ]; then
				cp -R "$_rl_snap/$_rl_name" "$_rl_live/$_rl_name"
				cp -R "$_rl_meta" "$_rl_live/$_rl_base"
				chmod 600 "$_rl_live/$_rl_name" "$_rl_live/$_rl_base" 2>/dev/null || true
				_rl_target=$(sed -n 's/^target=//p' "$_rl_live/$_rl_base" | head -n 1)
				_rl_set=$(sed -n 's/^set=//p' "$_rl_live/$_rl_base" | head -n 1)
				if [ -n "$_rl_target" ] && [ -n "$_rl_set" ]; then
					prefix_apply_nft "$_rl_live/$_rl_name" "$_rl_target" "$_rl_set" && _rl_pf_restored=1 || true
				fi
			fi
		done
	fi
	if [ "$_rl_pf_restored" = 1 ]; then
		prefix_direct_rules_last || true
	fi
	[ "$_rl_locked" = 1 ] && release_prefix_lock
	_rl_names=/etc/vpnsplit/name-files
	_rl_nsnap="$_rl_safe/side.name-files"
	if [ -f "${_rl_nsnap}.absent" ]; then
		rm -rf "$_rl_names"
	elif [ -d "$_rl_nsnap" ]; then
		mkdir -p "$_rl_names"
		for _rl_file in "$_rl_names"/*; do
			[ -f "$_rl_file" ] || continue
			case "$_rl_file" in *.meta) continue ;; esac
			_rl_name=${_rl_file##*/}
			if [ ! -f "$_rl_nsnap/$_rl_name" ] || ! cmp -s "$_rl_file" "$_rl_nsnap/$_rl_name"; then
				rm -f "$_rl_file" "$_rl_names/${_rl_name}.meta"
			fi
		done
		for _rl_file in "$_rl_nsnap"/*; do
			[ -f "$_rl_file" ] || continue
			case "$_rl_file" in *.meta) continue ;; esac
			_rl_name=${_rl_file##*/}
			if [ ! -f "$_rl_names/$_rl_name" ]; then
				cp -R "$_rl_file" "$_rl_names/$_rl_name"
				[ -f "$_rl_nsnap/${_rl_name}.meta" ] && cp -R "$_rl_nsnap/${_rl_name}.meta" "$_rl_names/${_rl_name}.meta"
				chmod 600 "$_rl_names/$_rl_name" "$_rl_names/${_rl_name}.meta" 2>/dev/null || true
			fi
		done
	fi
	_rl_cdir=$(dnsmasq_confdir)
	for _rl_conf in "${_rl_cdir}"/pilot-name-*.conf; do
		[ -f "$_rl_conf" ] || continue
		rm -f "$_rl_conf"
	done
	for _rl_conf in "$_rl_safe/side.pilot-names"/*; do
		[ -f "$_rl_conf" ] || continue
		mkdir -p "$_rl_cdir" 2>/dev/null || true
		cp -R "$_rl_conf" "$_rl_cdir"/
		chmod 600 "${_rl_cdir}/${_rl_conf##*/}" 2>/dev/null || true
	done
	[ "$_rl_noglob" = 1 ] && set -f || set +f
}

xray_check_overlap() {
	# Args: target_if target_ip target_prefix
	# Sets _xc_overlap="other_if|other_cidr" if any other network.* interface overlaps.
	_xco_if="$1"
	_xco_ip="$2"
	_xco_pfx="${3:-30}"
	_xc_overlap=""
	[ -n "$_xco_ip" ] || return 0
	_xco_glob=0
	case "$-" in *f*) _xco_glob=1 ;; esac
	set -f
	_xco_lines=$(uci show network 2>/dev/null | awk -F'[.=]' '
		$1 == "network" && ($3 == "ipaddr" || $3 == "netmask") {
			val = substr($0, index($0, "=") + 1)
			gsub(/^'\''|'\''$/, "", val)
			if ($3 == "ipaddr") ip[$2] = val
			else if ($3 == "netmask") mask[$2] = val
		}
		END {
			for (k in ip) print k "|" ip[k] "|" mask[k]
		}
	')
	[ "$_xco_glob" = 0 ] && set +f
	_xc_overlap=$(printf '%s\n' "$_xco_lines" | awk -F'|' -v tif="$_xco_if" -v tip="$_xco_ip" -v tpfx="$_xco_pfx" '
		function ip2num(s,    a, n) {
			n = split(s, a, ".")
			if (n != 4) return -1
			for (i = 1; i <= 4; i++) {
				if (a[i] !~ /^[0-9]+$/ || a[i] < 0 || a[i] > 255) return -1
			}
			return ((a[1] * 256 + a[2]) * 256 + a[3]) * 256 + a[4]
		}
		function mask2pfx(m,    num, p, bit) {
			if (m == "") return 32
			num = ip2num(m)
			if (num < 0) return 32
			p = 0
			bit = 2147483648
			while (bit >= 1) {
				if (num >= bit) { p++; num -= bit } else break
				bit = int(bit / 2)
			}
			return p
		}
		function net_of(num, pfx,    host) {
			if (pfx <= 0) return 0
			if (pfx >= 32) return num
			host = 2 ^ (32 - pfx)
			return int(num / host) * host
		}
		BEGIN {
			tnum = ip2num(tip)
			if (tnum < 0) exit 0
		}
		{
			oif = $1; oip = $2; omask = $3
			if (oif == "" || oif == tif || oif == "loopback") next
			sub(/ .*/, "", oip)
			opfx = 32
			if (index(oip, "/") > 0) {
				split(oip, parts, "/")
				oip = parts[1]
				opfx = parts[2] + 0
			} else if (omask != "") {
				opfx = mask2pfx(omask)
			}
			onum = ip2num(oip)
			if (onum < 0) next
			minp = (tpfx < opfx) ? tpfx : opfx
			if (net_of(tnum, minp) == net_of(onum, minp)) {
				print oif "|" oip "/" opfx
				exit 0
			}
		}
	')
}

xray_check_uci() {
	# Args: iface [expected_dev]
	# Sets _xc_exists (0|1), _xc_drift (comma-separated reasons), _xc_overlap (other_if|other_cidr)
	_xc_if="$1"
	_xc_exp_dev="$2"
	_xc_exists=0
	_xc_drift=""
	_xc_overlap=""
	if [ "$(uci -q get "network.${_xc_if}" 2>/dev/null)" != "interface" ]; then
		return 0
	fi
	_xc_exists=1
	_xc_add() {
		if [ -z "$_xc_drift" ]; then _xc_drift="$1"; else _xc_drift="${_xc_drift},$1"; fi
	}
	_xc_proto=$(uci -q get "network.${_xc_if}.proto" 2>/dev/null)
	[ "$_xc_proto" = "static" ] || _xc_add "proto"
	_xc_dev=$(uci -q get "network.${_xc_if}.device" 2>/dev/null)
	if [ -z "$_xc_dev" ] || { [ -n "$_xc_exp_dev" ] && [ "$_xc_dev" != "$_xc_exp_dev" ]; }; then
		_xc_add "device"
	fi
	_xc_ip=$(uci -q get "network.${_xc_if}.ipaddr" 2>/dev/null)
	_xc_mask=$(uci -q get "network.${_xc_if}.netmask" 2>/dev/null)
	_xc_ip_bare="$_xc_ip"
	_xc_is_30=0
	case "$_xc_ip" in
		*/30)
			_xc_ip_bare="${_xc_ip%/30}"
			_xc_is_30=1
			;;
		*/*)
			_xc_is_30=0
			;;
		*)
			if [ -n "$_xc_ip" ] && [ "$_xc_mask" = "255.255.255.252" ]; then
				_xc_is_30=1
			fi
			;;
	esac
	if [ "$_xc_is_30" != 1 ]; then
		_xc_add "subnet"
	else
		xray_check_overlap "$_xc_if" "$_xc_ip_bare" 30
		[ -n "$_xc_overlap" ] && _xc_add "overlap"
	fi
	_xc_gw=$(uci -q get "network.${_xc_if}.gateway" 2>/dev/null)
	[ -z "$_xc_gw" ] || _xc_add "gateway"
	_xc_dr=$(uci -q get "network.${_xc_if}.defaultroute" 2>/dev/null)
	[ "$_xc_dr" = "0" ] || _xc_add "defaultroute"
	_xc_pd=$(uci -q get "network.${_xc_if}.peerdns" 2>/dev/null)
	[ "$_xc_pd" = "0" ] || _xc_add "peerdns"

	_xc_rt_if=$(uci -q get "network.${_xc_if}_rt.interface" 2>/dev/null)
	_xc_rt_tgt=$(uci -q get "network.${_xc_if}_rt.target" 2>/dev/null)
	_xc_rt_tbl=$(uci -q get "network.${_xc_if}_rt.table" 2>/dev/null)
	_xc_rl_tbl=$(uci -q get "network.${_xc_if}_rule.lookup" 2>/dev/null)
	if [ "$_xc_rt_if" != "$_xc_if" ] || [ "$_xc_rt_tgt" != "0.0.0.0/0" ] || [ "$_xc_rt_tbl" != "100" ] || [ "$_xc_rl_tbl" != "100" ]; then
		_xc_add "table100"
	fi

	_xc_in_vpn=0
	_xc_in_other=0
	_xc_vpn_masq_ok=0
	_xc_zi=0
	while :; do
		_xc_zn=$(uci -q get "firewall.@zone[$_xc_zi].name" 2>/dev/null)
		[ -z "$_xc_zn" ] && break
		_xc_nets=$(uci -q get "firewall.@zone[$_xc_zi].network" 2>/dev/null)
		case " $_xc_nets " in
			*" $_xc_if "*)
				if [ "$_xc_zn" = "vpn" ]; then
					_xc_in_vpn=1
					_xc_zm=$(uci -q get "firewall.@zone[$_xc_zi].masq" 2>/dev/null)
					_xc_zmf=$(uci -q get "firewall.@zone[$_xc_zi].mtu_fix" 2>/dev/null)
					[ "$_xc_zm" = "1" ] && [ "$_xc_zmf" = "1" ] && _xc_vpn_masq_ok=1
				else
					_xc_in_other=1
				fi
				;;
		esac
		_xc_zi=$((_xc_zi + 1))
	done
	if [ "$_xc_in_vpn" != 1 ] || [ "$_xc_in_other" != 0 ]; then
		_xc_add "zone"
	elif [ "$_xc_vpn_masq_ok" != 1 ]; then
		_xc_add "zone_masq"
	fi

	_xc_fwd_ok=0
	_xc_fi=0
	while :; do
		_xc_fs=$(uci -q get "firewall.@forwarding[$_xc_fi].src" 2>/dev/null)
		_xc_fd=$(uci -q get "firewall.@forwarding[$_xc_fi].dest" 2>/dev/null)
		[ -z "$_xc_fs" ] && [ -z "$_xc_fd" ] && break
		if [ "$_xc_fs" = "lan" ] && [ "$_xc_fd" = "vpn" ]; then
			_xc_fwd_ok=1
			break
		fi
		_xc_fi=$((_xc_fi + 1))
	done
	[ "$_xc_fwd_ok" = 1 ] || _xc_add "forwarding"
}

xray_apply_uci() {
	# Args: iface dev [ipaddr|none]
	_xau_if="$1"
	_xau_dev="$2"
	_xau_ip="${3:-172.19.0.1}"

	uci -q set "network.${_xau_if}=interface"
	uci -q set "network.${_xau_if}.device=$_xau_dev"
	uci -q delete "network.${_xau_if}.gateway" 2>/dev/null || true
	uci -q set "network.${_xau_if}.defaultroute=0"
	uci -q set "network.${_xau_if}.peerdns=0"
	if [ "$_xau_ip" = "none" ]; then
		uci -q set "network.${_xau_if}.proto=none"
		uci -q delete "network.${_xau_if}.ipaddr" 2>/dev/null || true
		uci -q delete "network.${_xau_if}.netmask" 2>/dev/null || true
		uci -q delete "network.${_xau_if}_rt" 2>/dev/null || true
		uci -q delete "network.${_xau_if}_rule" 2>/dev/null || true
	else
		_xau_ip="${_xau_ip%/30}"
		[ -n "$_xau_ip" ] || _xau_ip="172.19.0.1"
		uci -q set "network.${_xau_if}.proto=static"
		uci -q set "network.${_xau_if}.ipaddr=$_xau_ip"
		uci -q set "network.${_xau_if}.netmask=255.255.255.252"
		uci -q set "network.${_xau_if}_rt=route"
		uci -q set "network.${_xau_if}_rt.interface=$_xau_if"
		uci -q set "network.${_xau_if}_rt.target=0.0.0.0/0"
		uci -q set "network.${_xau_if}_rt.table=100"
		uci -q set "network.${_xau_if}_rule=rule"
		uci -q set "network.${_xau_if}_rule.src=${_xau_ip}/32"
		uci -q set "network.${_xau_if}_rule.lookup=100"
	fi
	uci commit network >/dev/null 2>&1 || true

	# Remove interface from any non-vpn firewall zone and ensure zone 'vpn' + forwarding lan -> vpn.
	_xau_zidx=""
	_xau_zi=0
	while :; do
		_xau_zn=$(uci -q get "firewall.@zone[$_xau_zi].name" 2>/dev/null)
		[ -z "$_xau_zn" ] && break
		if [ "$_xau_zn" = "vpn" ]; then
			_xau_zidx="$_xau_zi"
		else
			_xau_nets=$(uci -q get "firewall.@zone[$_xau_zi].network" 2>/dev/null)
			case " $_xau_nets " in
				*" $_xau_if "*)
					uci -q del_list "firewall.@zone[$_xau_zi].network=$_xau_if" 2>/dev/null || true
					_xau_after=$(uci -q get "firewall.@zone[$_xau_zi].network" 2>/dev/null)
					case " $_xau_after " in
						*" $_xau_if "*)
							_xau_kept=""
							for _xau_w in $_xau_after; do
								[ "$_xau_w" = "$_xau_if" ] && continue
								_xau_kept="${_xau_kept:+$_xau_kept }$_xau_w"
							done
							if [ -n "$_xau_kept" ]; then
								uci -q set "firewall.@zone[$_xau_zi].network=$_xau_kept" 2>/dev/null || true
							else
								uci -q delete "firewall.@zone[$_xau_zi].network" 2>/dev/null || true
							fi
							;;
					esac
					;;
			esac
		fi
		_xau_zi=$((_xau_zi + 1))
	done
	if [ -z "$_xau_zidx" ]; then
		_xau_zsec=$(uci add firewall zone 2>/dev/null)
		uci -q set "firewall.${_xau_zsec}.name=vpn"
		uci -q set "firewall.${_xau_zsec}.input=REJECT"
		uci -q set "firewall.${_xau_zsec}.output=ACCEPT"
		uci -q set "firewall.${_xau_zsec}.forward=REJECT"
		uci -q set "firewall.${_xau_zsec}.masq=1"
		uci -q set "firewall.${_xau_zsec}.mtu_fix=1"
		uci -q add_list "firewall.${_xau_zsec}.network=$_xau_if"
	else
		uci -q set "firewall.@zone[$_xau_zidx].masq=1"
		uci -q set "firewall.@zone[$_xau_zidx].mtu_fix=1"
		_xau_nets=$(uci -q get "firewall.@zone[$_xau_zidx].network" 2>/dev/null)
		case " $_xau_nets " in
			*" $_xau_if "*) ;;
			*) uci -q add_list "firewall.@zone[$_xau_zidx].network=$_xau_if" ;;
		esac
	fi
	_xau_fwd_ok=0
	_xau_fi=0
	while :; do
		_xau_fs=$(uci -q get "firewall.@forwarding[$_xau_fi].src" 2>/dev/null)
		_xau_fd=$(uci -q get "firewall.@forwarding[$_xau_fi].dest" 2>/dev/null)
		[ -z "$_xau_fs" ] && [ -z "$_xau_fd" ] && break
		if [ "$_xau_fs" = "lan" ] && [ "$_xau_fd" = "vpn" ]; then
			_xau_fwd_ok=1
			break
		fi
		_xau_fi=$((_xau_fi + 1))
	done
	if [ "$_xau_fwd_ok" = 0 ]; then
		_xau_fsec=$(uci add firewall forwarding 2>/dev/null)
		uci -q set "firewall.${_xau_fsec}.src=lan"
		uci -q set "firewall.${_xau_fsec}.dest=vpn"
	fi
	uci commit firewall >/dev/null 2>&1 || true

	trigger_config_change network || { echo "network reload failed" >&2; exit 1; }
	trigger_config_change firewall || { echo "fw4 reload failed" >&2; exit 1; }
}

valid_xray_ua() {
	_vxu="$1"
	printf '%s\n' "$_vxu" | LC_ALL=C awk '
		BEGIN { ok = 0; lines = 0 }
		{
			lines++
			if (lines > 1 || length($0) < 1 || length($0) > 160 || $0 !~ /^[ -~]+$/ || $0 ~ /["'\''\\]/) {
				ok = 0
				exit 1
			}
			ok = 1
		}
		END { exit (lines == 1 && ok ? 0 : 1) }
	'
}


case "$CMD" in

stats)
	# Cheap counters for the live charts; safe to call every few seconds.
	echo "ts=$(date +%s)"
	read -r l1 l5 l15 rest < /proc/loadavg 2>/dev/null || true
	echo "load=$l1 $l5 $l15"
	awk '
		/^cpu / { printf "cpu_busy=%.0f\ncpu_idle=%.0f\n", $2+$3+$4+$7+$8, $5+$6; next }
		/^MemTotal:/ { printf "mem_total_kb=%s\n", $2; next }
		/^MemAvailable:/ { printf "mem_avail_kb=%s\n", $2; next }
	' /proc/stat /proc/meminfo 2>/dev/null
	_st_temp=""
	read -r _st_temp < /sys/class/thermal/thermal_zone0/temp 2>/dev/null || _st_temp=""
	echo "temp_mc=$_st_temp"
	_st_conns=""
	read -r _st_conns < /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || _st_conns=""
	echo "conns=$_st_conns"
	# The default route is the vpn while the house is on VPN. "Direct"
	# speed is the ISP interface in table main, never a vpn.
	tuns=$(list_vpns_cached)
	wan_dev=$(resolve_wan_dev "$tuns")
	echo "wan_dev=$wan_dev"
	extra_wan=""
	[ "$wan_dev" != "wan" ] && extra_wan="$wan_dev"
	_tun_devs=""
	for _ti in $tuns; do
		_tkd=$(vpn_netdev "$_ti" 2>/dev/null || true)
		if [ -n "$_tkd" ]; then
			_tun_devs="${_tun_devs:+$_tun_devs }$_tkd"
		else
			_tun_devs="${_tun_devs:+$_tun_devs }$_ti"
		fi
	done
	want_ifs=""
	for i in wan $_tun_devs $extra_wan; do
		[ -n "$i" ] || continue
		case " $want_ifs " in *" $i "*) continue ;; esac
		want_ifs="${want_ifs:+$want_ifs }$i"
	done
	echo "state=$(read_ifname_file /tmp/vpnsplit.active)"
	# Unified tiered per-device counters (samples /proc/net/dev + uptime_s right beside client counters).
	if ! usage_run_tick stats "$wan_dev" 0 0 0 "" "${_tun_devs:-$tuns}" "$want_ifs" 2>/dev/null; then
		read_stats_ifaces "$want_ifs" "$wan_dev"
		[ -n "$_RSI_UPTIME" ] && echo "uptime_s=$_RSI_UPTIME"
		[ -n "$_RSI_OUT" ] && printf '%s\n' "$_RSI_OUT"
	fi
	;;

health)
	# Local files and counters only. A stale probe is left for cron: this command
	# must finish inside the client's 15 second budget.
	ensure_probe_cron
	cron_running && echo "cron=1" || echo "cron=0"
	echo "hostname=$(uci -q get system.@system[0].hostname)"
	echo "state=$(read_ifname_file /tmp/vpnsplit.active)"
	migrate_legacy_force
	echo "force=$(read_ifname_file /etc/vpnsplit/force)"
	_mf=$(get_migrated_from)
	[ -n "$_mf" ] && echo "migrated_from=$_mf"
	nft list chain inet fw4 pilot_fullvpn >/dev/null 2>&1 && echo "full=1" || echo "full=0"
	echo "default_dev=$(ip route show default 2>/dev/null | awk 'NR==1{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"
	is_zapret_installed && echo "zapret_installed=1" || echo "zapret_installed=0"
	pidof nfqws2 >/dev/null 2>&1 && echo "zapret=1" || echo "zapret=0"
	now=$(date +%s)
	tuns=$(list_vpns_cached)
	echo "vpns=$tuns"
	if [ -z "$tuns" ]; then echo "vpns_missing=1"; fi
	for d in $tuns; do
		_d_type=$(vpn_type "$d")
		echo "${d}_type=$_d_type"
		_d_if=$(vpn_uci_iface "$d")
		[ -n "$_d_if" ] && echo "${d}_iface=$_d_if"
		_d_kdev=$(vpn_netdev "$d" 2>/dev/null || true)
		[ -n "$_d_kdev" ] && echo "${d}_dev=$_d_kdev"
		if [ "$_d_type" = xray ]; then
			echo "${d}_svc=$(xray_service_state)"
			[ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ] && echo "${d}_present=1" || echo "${d}_present=0"
			continue
		fi
		if [ "$_d_type" = pptp ] || [ "$_d_type" = l2tp ]; then
			if [ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ]; then
				echo "${d}_present=1"
			else
				echo "${d}_present=0"
			fi
			continue
		fi
		if [ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ]; then
			echo "${d}_present=1"
			hs=$(awg show "$_d_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
			if [ -z "$hs" ] || [ "$hs" -eq 0 ] 2>/dev/null; then
				hs=$(wg show "$_d_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
			fi
			if [ -n "$hs" ] && [ "$hs" -gt 0 ]; then echo "${d}_hs_age=$((now - hs))"; else echo "${d}_hs_age=-1"; fi
		else
			echo "${d}_present=0"
			echo "${d}_hs_age=-1"
		fi
	done
	# Do not run the probe here. BusyBox sh waits for a background job before
	# this SSH session can close, which blows the 15 second health budget.
	if [ -f "$PROBE_FILE" ]; then
		mtime=$(date -r "$PROBE_FILE" +%s 2>/dev/null || echo 0)
		age=$((now - mtime))
		echo "probe_age=$age"
		echo "probe_mtime=$mtime"
		cat "$PROBE_FILE"
	else
		echo "probe_age=-1"
	fi
	_cs=$(current_custom_scripts)
	if [ -n "$_cs" ]; then
		echo "custom_scripts=$_cs"
		_cs_sig=$(current_custom_scripts_sig)
		[ -n "$_cs_sig" ] && echo "custom_scripts_sig=$_cs_sig"
	fi
	dnsmasq_domain_rules_disabled && echo "domain_rules_disabled=1" || echo "domain_rules_disabled=0"
	;;

probe)
	# VPN probes and WAN probe via ifstatus wan / user DNS / fallback.
	# SSH does not wait for this; cron runs it every 20 seconds.
	run_probe
	if [ "$PILOT_CLIENT" = "cron" ]; then
		_cu_now=$(date +%s)
		_cu_last=$(cat /tmp/pilot-client-usage-at 2>/dev/null || echo 0)
		case "$_cu_last" in *[!0-9]*|"") _cu_last=0 ;; esac
		if [ $((_cu_now - _cu_last)) -ge 300 ]; then
			echo "$_cu_now" > /tmp/pilot-client-usage-at 2>/dev/null || true
			sh "$0" client-usage cron >/dev/null 2>&1 || true
		else
			_cr_tuns=$(list_vpns_cached)
			_cr_wan=$(resolve_wan_dev "$_cr_tuns")
			usage_run_tick cron_ram "$_cr_wan" 0 0 0 "" "$_cr_tuns" >/dev/null 2>&1 || true
		fi
	fi
	[ "$PILOT_CLIENT" != "cron" ] && [ -f "$PROBE_FILE" ] && cat "$PROBE_FILE"
	;;

status)
	ensure_probe_cron
	cron_running && echo "cron=1" || echo "cron=0"
	echo "hostname=$(uci -q get system.@system[0].hostname)"
	echo "uptime_s=$(cut -d. -f1 /proc/uptime)"
	echo "mem_avail_kb=$(awk '/MemAvailable/{print $2}' /proc/meminfo)"
	echo "temp_mc=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null)"
	echo "state=$(read_ifname_file /tmp/vpnsplit.active)"
	migrate_legacy_force
	echo "force=$(read_ifname_file /etc/vpnsplit/force)"
	_mf=$(get_migrated_from)
	[ -n "$_mf" ] && echo "migrated_from=$_mf"
	nft list chain inet fw4 pilot_fullvpn >/dev/null 2>&1 && echo "full=1" || echo "full=0"
	echo "default_dev=$(ip route show default | awk 'NR==1{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"
	is_zapret_installed && echo "zapret_installed=1" || echo "zapret_installed=0"
	pidof nfqws2 >/dev/null 2>&1 && echo "zapret=1" || echo "zapret=0"
	echo "dns=$(uci -q get dhcp.@dnsmasq[0].server)"
	now=$(date +%s)
	tuns=$(list_vpns_cached)
	echo "vpns=$tuns"
	if [ -z "$tuns" ]; then echo "vpns_missing=1"; fi
	for d in $tuns; do
		_d_type=$(vpn_type "$d")
		echo "${d}_type=$_d_type"
		_d_if=$(vpn_uci_iface "$d")
		[ -n "$_d_if" ] && echo "${d}_iface=$_d_if"
		_d_kdev=$(vpn_netdev "$d" 2>/dev/null || true)
		[ -n "$_d_kdev" ] && echo "${d}_dev=$_d_kdev"
		if [ "$_d_type" = xray ]; then
			echo "${d}_svc=$(xray_service_state)"
			if [ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ]; then
				echo "${d}_present=1"
				_d_addr=""
				[ -n "$_d_if" ] && _d_addr=$(uci -q get "network.$_d_if.ipaddr" 2>/dev/null)
				echo "${d}_addr=$_d_addr"
				echo "${d}_rx=$(cat "/sys/class/net/$_d_kdev/statistics/rx_bytes" 2>/dev/null)"
				echo "${d}_tx=$(cat "/sys/class/net/$_d_kdev/statistics/tx_bytes" 2>/dev/null)"
			else
				echo "${d}_present=0"
			fi
			continue
		fi
		if [ "$_d_type" = pptp ] || [ "$_d_type" = l2tp ]; then
			if [ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ]; then
				echo "${d}_present=1"
				echo "${d}_endpoint=$(uci -q get "network.$d.server" 2>/dev/null)"
				echo "${d}_addr=$(vpn_if_ipv4 "$d" "$_d_kdev")"
				echo "${d}_rx=$(cat "/sys/class/net/$_d_kdev/statistics/rx_bytes" 2>/dev/null)"
				echo "${d}_tx=$(cat "/sys/class/net/$_d_kdev/statistics/tx_bytes" 2>/dev/null)"
			else
				echo "${d}_present=0"
			fi
			continue
		fi
		if [ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ]; then
			echo "${d}_present=1"
			echo "${d}_endpoint=$(uci -q get "network.${d}_peer.endpoint_host"):$(uci -q get "network.${d}_peer.endpoint_port")"
			echo "${d}_addr=$(uci -q get "network.$d.addresses")"
			echo "${d}_peer_pk=$(uci -q get "network.${d}_peer.public_key")"
			hs=$(awg show "$_d_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
			if [ -z "$hs" ] || [ "$hs" -eq 0 ] 2>/dev/null; then
				hs=$(wg show "$_d_kdev" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
			fi
			if [ -n "$hs" ] && [ "$hs" -gt 0 ]; then
				echo "${d}_hs_age=$((now - hs))"
			else
				echo "${d}_hs_age=-1"
			fi
			t=$(awg show "$_d_kdev" transfer 2>/dev/null | awk '{print $2, $3; exit}')
			if [ -z "$t" ]; then
				t=$(wg show "$_d_kdev" transfer 2>/dev/null | awk '{print $2, $3; exit}')
			fi
			echo "${d}_rx=${t% *}"
			echo "${d}_tx=${t#* }"
		else
			echo "${d}_present=0"
		fi
	done
	# Probe + RTT (ms). BusyBox prints "time=12.345 ms"; empty ping_ms when unreachable.
	dev=$(read_ifname_file /tmp/vpnsplit.active)
	p_tun=""; p_tok=""
	per_tun_lines=""
	for d in $tuns; do
		_d_type=$(vpn_type "$d")
		_d_kdev=$(vpn_netdev "$d" 2>/dev/null || true)
		if [ "$_d_type" = xray ]; then
			p_ok=$(xray_probe "${_d_kdev:-$d}")
			echo "${d}_probe=$p_ok"
			echo "probe_${d}=$p_ok"
			echo "probe_${d}_ok=$p_ok"
			per_tun_lines="${per_tun_lines}probe_${d}=${p_ok}
probe_${d}_ok=${p_ok}
${d}_probe=${p_ok}
"
			if [ "$dev" = "$d" ]; then
				p_tun="$d"; p_tok="$p_ok"
			elif [ -z "$p_tun" ]; then
				p_tun="$d"; p_tok="$p_ok"
			fi
			continue
		fi
		t_targets=$(vpn_dns_candidates "$d" 2>/dev/null || true)
		if [ -z "$t_targets" ]; then
			echo "${d}_probe=unknown"
			echo "probe_${d}=unknown"
			echo "probe_${d}_ok=unknown"
			per_tun_lines="${per_tun_lines}probe_${d}=unknown
probe_${d}_ok=unknown
${d}_probe=unknown
"
			if [ "$dev" = "$d" ]; then
				p_tun="$d"; p_tok="unknown"
			elif [ -z "$p_tun" ]; then
				p_tun="$d"; p_tok="unknown"
			fi
			continue
		fi
		p_ok=0
		t_out=""
		if [ -n "$_d_kdev" ] && [ -d "/sys/class/net/$_d_kdev" ]; then
			for t_target in $t_targets; do
				t_out=$(ping -c 1 -W 2 -I "$_d_kdev" "$t_target" 2>/dev/null)
				if echo "$t_out" | grep -q 'time='; then
					p_ok=1
					break
				fi
			done
		fi
		if [ "$p_ok" -eq 1 ]; then
			echo "${d}_probe=1"
			echo "${d}_ping_ms=$(echo "$t_out" | sed -n 's/.*time=\([0-9.]*\).*/\1/p' | head -1)"
		else
			echo "${d}_probe=0"
		fi
		per_tun_lines="${per_tun_lines}probe_${d}=${p_ok}
probe_${d}_ok=${p_ok}
"
		if [ "$dev" = "$d" ]; then
			p_tun="$d"; p_tok="$p_ok"
		elif [ -z "$p_tun" ]; then
			p_tun="$d"; p_tok="$p_ok"
		fi
	done
	if ! w_res=$(probe_wan); then
		echo "probe_busy=1"
		if [ -f "$PROBE_FILE" ]; then cat "$PROBE_FILE"; fi
		exit 0
	fi
	p_ru=${w_res%%|*}; _r=${w_res#*|}
	ru_addr=${_r%%|*}; _r=${_r#*|}
	gw_ok=${_r%%|*}; _r=${_r#*|}
	wan_state=${_r%%|*}; _r=${_r#*|}
	w_dev=${_r%%|*}; w_gw=${_r#*|}
	echo "ru_probe=$p_ru"
	{
		echo "probe_ru=$p_ru"
		echo "probe_ru_addr=$ru_addr"
		echo "probe_gw=$gw_ok"
		echo "wan_state=$wan_state"
		echo "wan_dev=$w_dev"
		echo "wan_gw=$w_gw"
		echo "probe_vpn=$p_tun"
		echo "probe_vpn_ok=$p_tok"
		printf '%s' "$per_tun_lines"
	} > "${PROBE_FILE}.$$" && mv "${PROBE_FILE}.$$" "$PROBE_FILE"
	echo "probe_age=0"
	echo "probe_mtime=$now"
	cat "$PROBE_FILE"
	_cs=$(current_custom_scripts)
	if [ -n "$_cs" ]; then
		echo "custom_scripts=$_cs"
		_cs_sig=$(current_custom_scripts_sig)
		[ -n "$_cs_sig" ] && echo "custom_scripts_sig=$_cs_sig"
	fi
	dnsmasq_domain_rules_disabled && echo "domain_rules_disabled=1" || echo "domain_rules_disabled=0"
	# An empty active path file is an unknown path. Do not pretend it is awg0.
	if [ -z "$dev" ]; then
		echo "exit_ip="
	else
	# The exit address only changes with the path or the vpn's server;
	# polling ifconfig.me every 20 s would cost a second on each status.
	key="$dev|$(uci -q get "network.${dev}_peer.endpoint_host")"
	eip=""
	_eip_cached=0
	if [ -f /tmp/pilot-exitip ]; then
		read -r ekey ets eip < /tmp/pilot-exitip
		if [ "$ekey" = "$key" ]; then
			if [ "$eip" = "fail" ] && [ $((now - ets)) -lt 60 ]; then
				eip=""
				_eip_cached=1
			elif [ "$eip" != "fail" ] && [ $((now - ets)) -lt 300 ]; then
				_eip_cached=1
			else
				eip=""
			fi
		else
			eip=""
		fi
	fi
	if [ "$_eip_cached" -eq 0 ] && [ -z "$eip" ]; then
		case "$dev" in
			wan|direct) eip=$(curl -s -m 3 https://ifconfig.me) ;;
			*)
				_eip_dev=$(vpn_netdev "$dev" 2>/dev/null || echo "$dev")
				eip=$(curl -s -m 3 --interface "$_eip_dev" https://ifconfig.me)
				;;
		esac
		case "$eip" in
			*[!0-9a-f.:]*|"")
				eip=""
				echo "$key $now fail" > /tmp/pilot-exitip
				;;
			*)
				echo "$key $now $eip" > /tmp/pilot-exitip
				;;
		esac
	fi
	echo "exit_ip=$eip"
	fi
	;;

devices)
	# port|<name>|<link mbit> for each bridge port that is not Wi‑Fi.
	for p in /sys/class/net/br-lan/brif/*; do
		[ -e "$p" ] || continue
		name=${p##*/}
		case "$name" in phy*|wlan*) continue ;; esac
		spd=$(cat /sys/class/net/$name/speed 2>/dev/null)
		case "$spd" in ""|-*|*[!0-9]*) spd=0 ;; esac
		echo "port|$name|$spd"
	done
	# One line per device:
	# ip|mac|host|bypass|blocked|online|alias|static|mdns|link|connected_s|signal|blockby|iface|rate
	#   host    name the device sent with its DHCP request
	#   alias   name given in the app, kept by MAC in /etc/vpnsplit/device-names
	#   static  name of its DHCP reservation
	#   mdns    name it announces over mDNS/Bonjour (asked directly, cached in /tmp)
	#   online  associated to Wi‑Fi, or seen on a bridge port / ARP recently
	#   link    wifi2 | wifi5 | wifi6 | lan port name | "" (unknown)
	#   connected_s, signal  Wi‑Fi association time in seconds and dBm
	#   blockby mac | ip | ""  (how the internet block is keyed)
	#   iface   phyN-ap0 (Wi‑Fi radio N) or lan port; rate  Mbit/s: Wi‑Fi tx
	#           bitrate now, or the port's link speed
	# Devices with a fixed address never show up in the lease file; the
	# neighbour table and the bridge see everything that talked recently.
	mdns_refresh
	F=/etc/hotplug.d/iface/30-pc-bypass
	lan_ip=$(uci -q get network.lan.ipaddr); lan_ip=${lan_ip%%/*}
	[ -n "$lan_ip" ] || lan_ip="192.168.1.1"
	lan_cidr=$(lan_v4_cidr)
	lan_net=${lan_cidr%%/*}
	lan_pfx=${lan_cidr#*/}
	lan_mask=$(cidr2mask "$lan_pfx")
	{
		printf 'BY\t%s\n' "$(_pilot_extract_bypass_ips "$F")"
		printf 'BLI\t%s\n' "$(cat $BLOCK_LIST 2>/dev/null | tr '\n' ' ')"
		printf 'BLM\t%s\n' "$(cat $BLOCK_MACS 2>/dev/null | tr 'A-F\n' 'a-f ')"
		awk '{printf "L\t%s\t%s\t%s\n", $3, tolower($2), $4}' /tmp/dhcp.leases
		uci -q show dhcp | awk '
			/^dhcp\.[^.=]+=host$/ { split($0, a, /[.=]/); h[a[2]]=1; next }
			/^dhcp\.[^.=]+\.(name|mac|ip)=/ {
				split($0, a, /[.=]/); v=substr($0, index($0, "=") + 1)
				gsub(/^'\''/, "", v); sub(/'\''.*$/, "", v); val[a[2] "." a[3]]=v
			}
			END {
				for (s in h) {
					if (val[s ".mac"] != "") printf "S\t%s\t%s\t%s\n", val[s ".ip"], tolower(val[s ".mac"]), val[s ".name"]
					else if (val[s ".ip"] != "") printf "SI\t%s\t%s\n", val[s ".ip"], val[s ".name"]
				}
			}'
		ip -4 neigh show dev br-lan | awk '$2=="lladdr" {printf "N\t%s\t%s\t%s\n", $1, tolower($3), $NF; next} {printf "NI\t%s\t%s\n", $1, $NF}'
		awk 'NR>1 && $6=="br-lan" && $4!="00:00:00:00:00:00" {printf "N\t%s\t%s\tSTALE\n", $1, tolower($4)}' /proc/net/arp
		for p in /sys/class/net/br-lan/brif/*; do
			[ -f $p/port_no ] && printf 'P\t%s\t%s\t%s\n' "$(($(cat $p/port_no)))" "${p##*/}" "$(cat /sys/class/net/${p##*/}/speed 2>/dev/null)"
		done
		for d in $(ls /sys/class/net/br-lan/brif/); do
			freq=$(iw dev $d info 2>/dev/null | awk '/channel/ {gsub(/\(/, "", $3); print $3; exit}')
			[ -n "$freq" ] || continue
			iw dev $d station dump | awk -v f="$freq" -v d="$d" '
				function out() { if (m != "") printf "W\t%s\t%s\t%s\t%s\t%s\t%s\n", m, f, c, s, d, r }
				/^Station/ { out(); m=tolower($2); c=""; s=""; r="" }
				/connected time:/ { c=$3 }
				/^[ \t]*signal:/ { s=$2 }
				/tx bitrate:/ { r=int($3) }
				END { out() }'
		done
		brctl showmacs br-lan | awk 'NR>1 && $3=="no" {printf "F\t%s\t%s\n", $1, tolower($2)}'
		[ -f $NAMES ] && awk -F'\t' 'NF>=2 {printf "A\t%s\t%s\n", tolower($1), $2}' $NAMES
		[ -f $MDNS_CACHE ] && awk -F'\t' '$3!="" {printf "M\t%s\t%s\n", $1, $3}' $MDNS_CACHE
	} 2>/dev/null | awk -F'\t' -v lan="$lan_ip" -v lnet="$lan_net" -v lmask="$lan_mask" '
		function band(a, m) { return (m == 0) ? 0 : int(a / (256 - m)) * (256 - m) }
		function valid_lan_ip(x,    a, i) {
			if (x == "" || x == lan || x == lnet || x == lbcast) return 0
			if (split(x, a, ".") != 4) return 0
			for (i = 1; i <= 4; i++) {
				if (band(a[i] + 0, nm[i]) != nt[i]) return 0
			}
			return 1
		}
		BEGIN {
			split(lmask, nm, ".")
			split(lnet, nt, ".")
			for (i = 1; i <= 4; i++) {
				nm[i] += 0; nt[i] += 0
				bc[i] = nt[i] + (255 - nm[i])
			}
			lbcast = bc[1] "." bc[2] "." bc[3] "." bc[4]
		}
		function add(m) { if (m != "" && !(m in seen)) { seen[m]=1; order[++n]=m } }
		function add_ip(x) { if (valid_lan_ip(x) && !(x in seen_ip)) { seen_ip[x]=1; ip_order[++nip_only]=x } }
		$1=="BY" { k=split($2, a, " "); for (i=1; i<=k; i++) { by[a[i]]=1; add_ip(a[i]) }; next }
		$1=="BLI" { k=split($2, a, " "); for (i=1; i<=k; i++) { bli[a[i]]=1; add_ip(a[i]) }; next }
		$1=="BLM" { k=split($2, a, " "); for (i=1; i<=k; i++) blm[a[i]]=1; next }
		$1=="P" { port[$2]=$3; speed[$3]=$4; next }
		$1=="L" { add($3); lip[$3]=$2; if ($4 != "*") host[$3]=$4; next }
		$1=="S" { add($3); if ($2 != "" && !($3 in sip)) sip[$3]=$2; sname[$3]=$4; next }
		$1=="SI" { add_ip($2); siname[$2]=$3; next }
		$1=="N" {
			if (!valid_lan_ip($2)) next
			add($3)
			if (!($3 in nip)) nip[$3]=$2
			if ($4 == "REACHABLE") live[$3]=1
			next
		}
		$1=="NI" { if ($3 == "REACHABLE") { add_ip($2); live_ip[$2]=1 }; next }
		$1=="W" { wf[$2]=$3; wc[$2]=$4; ws[$2]=$5; wi[$2]=$6; wr[$2]=$7; live[$2]=1; next }
		$1=="F" { fp[$3]=$2; live[$3]=1; add($3); next }
		$1=="A" { alias[$2]=$3; next }
		$1=="M" { mdns[$2]=$3; next }
		END {
			for (i=1; i<=n; i++) {
				m=order[i]
				ip = (m in lip) ? lip[m] : ((m in nip) ? nip[m] : sip[m])
				if (ip == lan) continue
				if (ip != "" && (ip in used)) continue
				if (ip == "") {
					if (!(m in fp)) continue
					p0=port[fp[m]]
					if (p0 ~ /^(phy|wlan)/ || p0 == "") continue
				} else used[ip]=1
				link=""; ifc=""; rate=""
				if (m in wf) { f=wf[m]+0; link = f > 5925 ? "wifi6" : (f >= 4900 ? "wifi5" : "wifi2"); ifc=wi[m]; rate=wr[m] }
				else if (m in fp) { p=port[fp[m]]; if (p !~ /^(phy|wlan)/) { link=p; ifc=p; if (speed[p]+0 > 0) rate=speed[p] } }
				kb = (m in blm) ? "mac" : ((ip in bli) ? "ip" : "")
				on = (m in live) || (ip != "" && (ip in live_ip))
				md = (m in mdns) ? mdns[m] : ((ip != "" && ("ip:" ip) in mdns) ? mdns["ip:" ip] : "")
				printf "%s|%s|%s|%d|%d|%d|%s|%s|%s|%s|%s|%s|%s|%s|%s\n", ip, m, host[m], (ip in by), (kb != ""), on, alias[m], sname[m], md, link, wc[m], ws[m], kb, ifc, rate
			}
			for (i=1; i<=nip_only; i++) {
				x=ip_order[i]
				if (x in used) continue
				used[x]=1
				kb = (x in bli) ? "ip" : ""
				md = (("ip:" x) in mdns) ? mdns["ip:" x] : ""
				al = (("ip:" x) in alias) ? alias["ip:" x] : ""
				printf "%s|||%d|%d|%d|%s|%s|%s||||%s||\n", x, (x in by), (x in bli), (x in live_ip), al, siname[x], md, kb
			}
		}'
	;;

device-info)
	# What each device says it is, for the model and picture in the app.
	# One line per device seen in the last week:
	#   mac|model|name|services|homekit|upnp_vendor|upnp_model|upnp_type|dhcp_vendor
	#   model     Apple product id (Mac16,10, AppleTV11,1), Chromecast/HomeKit/printer model
	#             or a self-report from set-self-model when mDNS has none (iPhone/iPad)
	#   name      the name it announces its services under ("Кухня")
	#   services  DNS-SD service types without "_" and protocol: airplay,companion-link,hap…
	#   homekit   HomeKit accessory category number
	#   dhcp_vendor  DHCP option 60 (android-dhcp-14…), only with the vendor hook on
	# Last line: vendor_hook=0|1
	devinfo_refresh
	{
		[ -f $DEVINFO ] && sed 's/^/I\t/' $DEVINFO
		[ -f $DHCP_VC ] && sed 's/^/V\t/' $DHCP_VC
		[ -f $SELF_MODELS ] && sed 's/^/S\t/' $SELF_MODELS
	} 2>/dev/null | awk -F'\t' '
		function add(m) { if (!(m in seen)) { seen[m]=1; o[++n]=m } }
		$1=="I" { add($2); r[$2]=$4 "|" $5 "|" $6 "|" $7 "|" $8 "|" $9 "|" $10; next }
		$1=="V" { add($2); v[$2]=$3; next }
		$1=="S" { add($2); self[$2]=$3; next }
		END {
			for (i=1; i<=n; i++) {
				m=o[i]
				split((m in r) ? r[m] : "||||||", f, "|")
				# mDNS / UPnP win when they have a model; otherwise the app
				# self-report (iPhone/iPad never put a product id on the LAN).
				if (f[1] == "" && (m in self)) f[1]=self[m]
				printf "%s|%s|%s|%s|%s|%s|%s|%s|%s\n", m, f[1], f[2], f[3], f[4], f[5], f[6], f[7], v[m]
			}
		}'
	[ -f $VC_HOOK ] && echo "vendor_hook=1" || echo "vendor_hook=0"
	;;

clients-json)
	# Fingerprints for icons. Does not replace device-info. oui_vendor stays
	# empty; the app fills it from the bundled table. Icon URLs are emitted
	# only when they are http on that row's own literal address.
	devinfo_refresh
	{
		awk 'NF>=4 {
			mac=tolower($2); ip=$3; host=$4
			if (host == "*") host=""
			print "L\t" mac "\t" ip "\t" host
		}' "${PILOT_DHCP_LEASES:-/tmp/dhcp.leases}" 2>/dev/null
		ip -4 neigh show dev br-lan 2>/dev/null | awk '$2=="lladdr" { print "N\t" tolower($3) "\t" $1 }'
		[ -f $DEVINFO ] && sed 's/^/I\t/' $DEVINFO
		[ -f $DHCP_VC ] && sed 's/^/V\t/' $DHCP_VC
		[ -f $SELF_MODELS ] && sed 's/^/S\t/' $SELF_MODELS
	} 2>/dev/null | awk -F'\t' '
		function add(m) { if (m == "") return; if (!(m in seen)) { seen[m]=1; o[++n]=m } }
		function hexbyte(s, i, c, v, d) {
			v = 0
			for (i = 1; i <= length(s); i++) {
				c = tolower(substr(s, i, 1))
				v *= 16
				d = index("0123456789abcdef", c)
				if (d > 0) v += d - 1
			}
			return v
		}
		function laa(m, hex, b) {
			hex = tolower(m); gsub(/:/, "", hex)
			if (length(hex) < 2) return 0
			b = hexbyte(substr(hex, 1, 2))
			return int(b / 2) % 2
		}
		function nz(s) { return s == "" ? "\034" : s }
		$1=="L" { add($2); if ($3 != "") ip[$2]=$3; if ($4 != "") host[$2]=$4; next }
		$1=="N" { add($2); if (!($2 in ip) && $3 != "") ip[$2]=$3; next }
		$1=="I" { add($2); mdns[$2]=$4; if ($9 != "") upnp_model[$2]=$9; if ($11 != "") upnp_icon[$2]=$11; next }
		$1=="V" { add($2); dhcp_v[$2]=$3; dhcp_fp[$2]=$4; next }
		$1=="S" { add($2); self[$2]=$3; next }
		END {
			for (i = 1; i <= n; i++) {
				m = o[i]
				model = mdns[m]
				if (model == "" && (m in self)) model = self[m]
				printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", nz(m), nz(ip[m]), (laa(m) ? 1 : 0), nz(host[m]), nz(model), nz(dhcp_v[m]), nz(dhcp_fp[m]), nz(upnp_model[m]), nz(upnp_icon[m])
			}
		}' | {
		_tab=$(printf '\t')
		_sep=$(printf '\034')
		while IFS="$_tab" read -r mac ip laa host model vendor fp upnp icon; do
			[ -n "$mac" ] || continue
			[ "$icon" = "$_sep" ] && icon=""
			[ "$ip" = "$_sep" ] && ip=""
			safe=""
			if [ -n "$icon" ] && [ -n "$ip" ]; then
				safe=$(same_device_http "$icon" "$ip")
			fi
			[ -n "$safe" ] || safe="$_sep"
			printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mac" "$ip" "$laa" "$host" "$model" "$vendor" "$fp" "$upnp" "$safe"
		done
	} | awk -F'\t' '
		function un(s) { return s == "\034" ? "" : s }
		function jesc(s, t) {
			s = un(s)
			t = un(s)
			gsub(/\\/, "\\\\", t)
			gsub(/"/, "\\\"", t)
			gsub(/\t/, "\\t", t)
			gsub(/\r/, "", t)
			gsub(/\n/, "\\n", t)
			return t
		}
		BEGIN { print "{\"clients\":[" }
		{
			printf "%s{\"mac\":\"%s\",\"ip\":\"%s\",\"is_random_mac\":%s,\"hostname\":\"%s\",\"mdns_model\":\"%s\",\"dhcp_vendor_class\":\"%s\",\"dhcp_options_fingerprint\":\"%s\",\"upnp_model\":\"%s\",\"upnp_icon_url\":\"%s\",\"oui_vendor\":\"\",\"rssi\":null}",
				(NR > 1 ? "," : ""), jesc($1), jesc($2), ($3 == "1" ? "true" : "false"), jesc($4), jesc($5), jesc($6), jesc($7), jesc($8), jesc($9)
		}
		END { print "]}" }
	'
	;;

client-rates)
	# Per-device client-perspective rx/tx traffic counters and computed rates (B/s) from unified engine.
	# Safe, read-only: does not alter routing, offload settings, bypass, or limits.
	_cr_tuns=$(list_vpns_cached)
	_cr_wan=$(resolve_wan_dev "$_cr_tuns")
	usage_run_tick rates "$_cr_wan" 0 0 0 "" "$_cr_tuns" || exit $?
	;;

client-usage)
	# Per-device daily (31d) and monthly (12m) client-perspective byte totals from unified tiered engine.
	# Optional args: <mac> and/or "force"|"cron" (without force/cron, never flushes to flash).
	filter_mac=""
	_cu_flush=""
	for _cu_arg in "$@"; do
		case "$_cu_arg" in
			force|cron) _cu_flush=$_cu_arg ;;
			*)
				_cu_m=$(printf '%s' "$_cu_arg" | tr 'A-Z' 'a-z')
				case "$_cu_m" in *[!0-9a-f:]*|"") ;; *) filter_mac=$_cu_m ;; esac
				;;
		esac
	done
	_cu_tuns=$(list_vpns_cached)
	_cu_wan=$(resolve_wan_dev "$_cu_tuns")
	usage_run_tick usage "$_cu_wan" 0 0 0 "$filter_mac" "$_cu_tuns" "" "$_cu_flush" || exit $?
	;;

set-self-model)
	# set-self-model <Apple product id>: remember this SSH client's model by
	# its LAN MAC. iOS/iPadOS advertise apple-mobdev2 without a model TXT;
	# the app sends utsname.machine (iPhone17,3…) on connect so DeviceArt
	# can show the right picture. Idempotent, no network changes.
	code=$1
	case "$code" in
		""|*[!A-Za-z0-9,]*) echo "bad model" >&2; exit 1 ;;
	esac
	echo "$code" | grep -qE '^[A-Za-z]+[0-9]+,[0-9]+$' || { echo "bad model" >&2; exit 1; }
	cip=${SSH_CLIENT%% *}
	[ -n "$cip" ] || { echo "no client ip" >&2; exit 1; }
	# mac_of_ip: leases → neigh … dev br-lan → dhcp.@host (not bare neigh where $2=dev).
	mac=$(mac_of_ip "$cip")
	[ -n "$mac" ] && [ ${#mac} -eq 17 ] || { echo "unknown client mac" >&2; exit 1; }
	mkdir -p /etc/vpnsplit
	umask 077
	{ grep -v "^$mac	" $SELF_MODELS 2>/dev/null; printf '%s\t%s\n' "$mac" "$code"; } > $SELF_MODELS.$$ && mv $SELF_MODELS.$$ $SELF_MODELS
	# Keep the live cache in step so the next device-info read sees it.
	now=$(date +%s)
	if [ -f $DEVINFO ] && grep -q "^$mac	" $DEVINFO 2>/dev/null; then
		awk -F'\t' -v OFS='\t' -v m="$mac" -v c="$code" -v now="$now" '
			$1==m { $2=now; $3=c; print; next }
			{ print }
		' $DEVINFO > $DEVINFO.tmp && mv $DEVINFO.tmp $DEVINFO
	else
		printf '%s\t%s\t%s\t\t\t\t\t\t\n' "$mac" "$now" "$code" >> $DEVINFO
	fi
	echo "mac=$mac"
	echo "model=$code"
	;;

set-vendor-hook)
	# set-vendor-hook on|off: remember DHCP option 60 and option 55 per lease.
	# A dnsmasq hotplug hook writing to /tmp; dnsmasq itself stays as it is.
	# File: mac <TAB> vendor_class <TAB> options_fingerprint
	case "$1" in
	on)
		mkdir -p ${VC_HOOK%/*}
		cat > $VC_HOOK.tmp << 'EOS'
#!/bin/sh
# RouterPilot: DHCP opt 60 + opt 55 fingerprint per device, for clients-json.
case "$ACTION" in add|update) ;; *) exit 0 ;; esac
[ -n "$MACADDR" ] || exit 0
[ -n "$DNSMASQ_VENDOR_CLASS$DNSMASQ_REQUESTED_OPTIONS" ] || exit 0
F=/tmp/pilot-dhcp-vendor
m=$(echo "$MACADDR" | tr 'A-F' 'a-f')
v=$(printf '%s' "$DNSMASQ_VENDOR_CLASS" | tr -d '\t|\r\n' | cut -c1-64)
fp=$(printf '%s' "$DNSMASQ_REQUESTED_OPTIONS" | tr -d '\t|\r\n ' | cut -c1-128)
{ grep -v "^$m	" $F 2>/dev/null; printf '%s\t%s\t%s\n' "$m" "$v" "$fp"; } > $F.$$ && mv $F.$$ $F
EOS
		mv $VC_HOOK.tmp $VC_HOOK
		;;
	off) rm -f $VC_HOOK $DHCP_VC ;;
	*) echo "on or off" >&2; exit 1 ;;
	esac
	sync_sysupgrade_conf || true
	echo ok
	;;

cmdlog)
	# cmdlog [lines]: newest entries of the command journal, oldest first.
	n=${1:-200}
	case "$n" in ""|*[!0-9]*) echo "lines must be a number" >&2; exit 1 ;; esac
	[ "$n" -ge 1 ] && [ "$n" -le 1200 ] || { echo "lines must be 1..1200" >&2; exit 1; }
	tail -n "$n" $CMDLOG 2>/dev/null
	;;

cmdlog-clear)
	: > $CMDLOG
	echo ok
	;;

ctl-list)
	# Per-device limits and where each device stands right now.
	#   tz=<posix tz>  now=<ISO weekday> <HH:MM>  (schedules follow router time)
	#   active=0|1     the nft table is loaded;  cron=0|1  the minute tick is on
	#   rule=mac|down_kbit|up_kbit|daily_min|cutoff|schedule|used_min|off_reason
	echo "tz=$(cat /etc/TZ 2>/dev/null)"
	echo "now=$(date '+%u %H:%M')"
	nft list table netdev pilot_ctl >/dev/null 2>&1 && echo "active=1" || echo "active=0"
	grep -q '# pilot-ctl' $CRON 2>/dev/null && echo "cron=1" || echo "cron=0"
	[ -s $CTL_RULES ] || exit 0
	ctl_migrate_zones
	st=$(ctl_eval)
	{
		awk -F'\t' 'NF >= 6 {print "R", $1, $2, $3, $4, $5, $6, $7, $8}' $CTL_RULES
		echo "$st" | awk 'NF >= 2 {print "E", $0}'
	} | awk '$1 == "E" { u[$2] = $3; w[$2] = $4; next }
		{ r[++n] = $2; line[$2] = $2 "|" $3 "|" $4 "|" $5 "|" $6 "|" $7; zone[$2]=$8; label[$2]=$9 }
		END { for (i = 1; i <= n; i++) print "rule=" line[r[i]] "|" (u[r[i]] + 0) "|" w[r[i]] "|" label[r[i]] "|" zone[r[i]] }'
	;;

ctl-set)
	# ctl-set <mac>; stdin: down=<kbit/s> up=<kbit/s> daily=<minutes>
	# cutoff=<HH:MM|-> schedule=<spec|->, one per line, missing ones kept;
	# "clear=1" removes every limit of the device.
	mac=$(echo "$1" | tr 'A-F' 'a-f')
	valid_mac "$mac" || { echo "bad mac" >&2; exit 1; }
	ctl_migrate_zones
	old=$(awk -F'\t' -v m="$mac" '$1 == m' $CTL_RULES 2>/dev/null)
	C_DOWN=$(echo "$old" | cut -f2); C_UP=$(echo "$old" | cut -f3); C_DAILY=$(echo "$old" | cut -f4)
	C_CUT=$(echo "$old" | cut -f5); C_SCH=$(echo "$old" | cut -f6); CLEAR=0
	C_ZONE=$(echo "$old" | cut -f7); C_LABEL=$(echo "$old" | cut -f8); C_TZDATA=""; HAS_ZONE=0
	while IFS= read -r line; do
		line=$(echo "$line" | tr -d '\r')
		v=${line#*=}
		case "${line%%=*}" in
			down) C_DOWN=$v ;; up) C_UP=$v ;; daily) C_DAILY=$v ;;
			cutoff) C_CUT=$v ;; schedule) C_SCH=$v ;; clear) CLEAR=$v ;;
			timezone) C_LABEL=$v; HAS_ZONE=1 ;; tzdata) C_TZDATA=$v ;;
		esac
	done
	: ${C_DOWN:=0} ${C_UP:=0} ${C_DAILY:=0}
	[ -n "$C_CUT" ] || C_CUT=-
	[ -n "$C_SCH" ] || C_SCH=-
	for n in "$C_DOWN" "$C_UP"; do
		case "$n" in *[!0-9]*) echo "speed must be a number of kbit/s" >&2; exit 1 ;; esac
		[ ${#n} -le 7 ] && [ "$n" -le 1000000 ] || { echo "speed must be 0..1000000 kbit/s" >&2; exit 1; }
		[ "$n" = 0 ] || [ "$n" -ge 64 ] || { echo "speed below 64 kbit/s would cut the device off" >&2; exit 1; }
	done
	case "$C_DAILY" in *[!0-9]*) echo "daily time must be minutes" >&2; exit 1 ;; esac
	[ ${#C_DAILY} -le 4 ] && [ "$C_DAILY" -le 1440 ] || { echo "daily time must be 0..1440 minutes" >&2; exit 1; }
	echo "$C_CUT" | grep -qE '^(-|([01][0-9]|2[0-3]):[0-5][0-9])$' || { echo "cutoff must be HH:MM or -" >&2; exit 1; }
	if [ "$C_SCH" != - ]; then
		T='([01][0-9]|2[0-3]):[0-5][0-9]'
		[ ${#C_SCH} -le 300 ] && echo "$C_SCH" | grep -qE "^[1-7]+@$T-($T|24:00)(;[1-7]+@$T-($T|24:00))*$" || { echo "bad schedule" >&2; exit 1; }
		echo "$C_SCH" | tr ';' '\n' | awk -F'[@-]' '{ a = $2; b = $3; gsub(":", "", a); gsub(":", "", b); if (a + 0 >= b + 0) bad = 1 } END { exit bad }' || { echo "schedule window ends before it starts" >&2; exit 1; }
	fi
	if [ "$HAS_ZONE" = 1 ]; then
		[ ${#C_LABEL} -le 100 ] && printf '%s\n' "$C_LABEL" | LC_ALL=C grep -qE '^[A-Za-z0-9_+.-]+(/[A-Za-z0-9_+.-]+)*$' || { echo "bad timezone" >&2; exit 1; }
		[ -n "$C_TZDATA" ] && [ ${#C_TZDATA} -le 131072 ] || { echo "timezone data missing or too large" >&2; exit 1; }
		umask 077
		mkdir -p "$CTL_ZONES" && chmod 700 "$CTL_ZONES" || exit 1
		TZ_TMP=$(mktemp "$CTL_ZONES/zone.XXXXXX") || exit 1
		trap 'rm -f "$TZ_TMP"' EXIT
		printf '%s' "$C_TZDATA" | base64 -d > "$TZ_TMP" || { echo "bad timezone data" >&2; exit 1; }
		[ "$(head -c 4 "$TZ_TMP")" = TZif ] || { echo "timezone requires TZif data" >&2; exit 1; }
		C_ZONE=$CTL_ZONES/$mac
		mv "$TZ_TMP" "$CTL_ZONES/$mac" || exit 1
	fi
	[ -n "$C_ZONE" ] || C_ZONE=$(tr -d '\r\n\t ' < /etc/TZ 2>/dev/null)
	[ -n "$C_ZONE" ] || C_ZONE=UTC0
	[ -n "$C_LABEL" ] || C_LABEL=-
	touch $CTL_RULES
	cp $CTL_RULES $CTL_RULES.bak
	grep -v "^$mac	" $CTL_RULES > $CTL_RULES.tmp
	if [ "$CLEAR" != 1 ] && { [ "$C_DOWN$C_UP$C_DAILY" != 000 ] || [ "$C_CUT$C_SCH" != -- ]; }; then
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mac" "$C_DOWN" "$C_UP" "$C_DAILY" "$C_CUT" "$C_SCH" "$C_ZONE" "$C_LABEL" >> $CTL_RULES.tmp
	fi
	mv $CTL_RULES.tmp $CTL_RULES
	if [ -s $CTL_RULES ]; then
		ctl_nft > /tmp/pilot_ctl_test.nft
		nft -c -f /tmp/pilot_ctl_test.nft 2>/dev/null || { rm -f /tmp/pilot_ctl_test.nft; mv -f $CTL_RULES.bak $CTL_RULES 2>/dev/null; echo "invalid nftables syntax" >&2; exit 1; }
		rm -f /tmp/pilot_ctl_test.nft
	fi
	if ! ctl_apply; then
		mv -f $CTL_RULES.bak $CTL_RULES 2>/dev/null
		ctl_apply >/dev/null 2>&1 || true
		echo "nft rejected the rules" >&2
		exit 1
	fi
	rm -f $CTL_RULES.bak
	echo ok
	;;

ctl-tick)
	# Cron, every minute: charge daily time, switch devices on and off.
	# A firewall reload wipes runtime pilot_prefix rules. Put back any that the meta files still describe.
	prefix_restore_rules || true
	[ -s $CTL_RULES ] || exit 0
	nft list table netdev pilot_ctl >/dev/null 2>&1 || nft -f $CTL_NFT 2>/dev/null
	ctl_sync "$(ctl_eval "$([ "$1" = count ] && echo 1)")"
	;;

ctl-clear)
	# Every device limit off: rules, table, cron tick.
	rm -f $CTL_RULES
	ctl_apply
	echo ok
	;;

set-block)
	# set-block <ip> <mac|-> on|off. Blocks by MAC; by IP only when the MAC
	# is unknown. Turning it on or off also clears an older IP entry.
	ip=$1; mac=$(echo "$2" | tr 'A-F' 'a-f'); mode=$3
	valid_ipv4 "$ip" || { echo "bad ip" >&2; exit 1; }
	[ "$mac" = "-" ] && mac=""
	[ -z "$mac" ] || valid_mac "$mac" || { echo "bad mac" >&2; exit 1; }
	case "$mode" in on|off) ;; *) echo "mode must be on or off" >&2; exit 1 ;; esac
	touch $BLOCK_LIST $BLOCK_MACS
	cp $BLOCK_LIST $BLOCK_LIST.bak
	cp $BLOCK_MACS $BLOCK_MACS.bak
	rollback_block() {
		mv -f $BLOCK_LIST.bak $BLOCK_LIST 2>/dev/null
		mv -f $BLOCK_MACS.bak $BLOCK_MACS 2>/dev/null
		write_block_nft >/dev/null 2>&1 || true
	}
	grep -vxF "$ip" $BLOCK_LIST > $BLOCK_LIST.tmp
	[ "$mode" = on ] && [ -z "$mac" ] && echo "$ip" >> $BLOCK_LIST.tmp
	if [ -n "$mac" ]; then
		grep -vxF "$mac" $BLOCK_MACS > $BLOCK_MACS.tmp
		[ "$mode" = on ] && echo "$mac" >> $BLOCK_MACS.tmp
		mv $BLOCK_MACS.tmp $BLOCK_MACS
	fi
	mv $BLOCK_LIST.tmp $BLOCK_LIST
	write_block_nft || { rollback_block; exit 1; }
	if [ "$mode" = on ]; then
		if [ -n "$mac" ]; then
			nft get element inet fw4 pilot_blockmac "{ $mac }" >/dev/null 2>&1 || { rollback_block; echo "block set does not contain $mac" >&2; exit 1; }
		else
			nft get element inet fw4 pilot_block4 "{ $ip }" >/dev/null 2>&1 || { rollback_block; echo "block set does not contain $ip" >&2; exit 1; }
		fi
	else
		if [ -n "$mac" ]; then
			nft get element inet fw4 pilot_blockmac "{ $mac }" >/dev/null 2>&1 && { rollback_block; echo "block set still contains $mac" >&2; exit 1; }
		else
			nft get element inet fw4 pilot_block4 "{ $ip }" >/dev/null 2>&1 && { rollback_block; echo "block set still contains $ip" >&2; exit 1; }
		fi
	fi
	rm -f $BLOCK_LIST.bak $BLOCK_MACS.bak
	echo "blocked=$mode dropped=$(drop_flows $ip)"
	;;

migrate-block)
	# Move blocks kept by IP to the MAC behind that address now. Entries
	# whose MAC is unknown stay by IP. Nothing is unblocked on the way.
	touch $BLOCK_LIST $BLOCK_MACS
	cp $BLOCK_MACS $BLOCK_MACS.tmp
	: > $BLOCK_LIST.tmp
	moved=0; kept=0
	for ip in $(cat $BLOCK_LIST); do
		mac=$(mac_of_ip "$ip")
		if [ -n "$mac" ]; then
			grep -qxF "$mac" $BLOCK_MACS.tmp || echo "$mac" >> $BLOCK_MACS.tmp
			moved=$((moved + 1))
		else
			echo "$ip" >> $BLOCK_LIST.tmp
			kept=$((kept + 1))
		fi
	done
	mv $BLOCK_MACS.tmp $BLOCK_MACS
	mv $BLOCK_LIST.tmp $BLOCK_LIST
	write_block_nft
	echo "ok moved=$moved kept=$kept"
	;;

set-name)
	# set-name <ip> <mac> <name>: static lease with a readable name.
	ip=$1; mac=$2; name=$3
	valid_ipv4 "$ip" || { echo "bad ip" >&2; exit 1; }
	case "$mac" in *[!0-9a-fA-F:]*|"") echo "bad mac" >&2; exit 1 ;; esac
	case "$name" in *[!A-Za-z0-9-]*|"") echo "name: latin letters, digits and dash only" >&2; exit 1 ;; esac
	i=0; found=""
	while uci -q get dhcp.@host[$i] >/dev/null 2>&1; do
		if [ "$(uci -q get dhcp.@host[$i].mac | tr 'A-F' 'a-f')" = "$(echo $mac | tr 'A-F' 'a-f')" ]; then found=$i; break; fi
		i=$((i + 1))
	done
	if [ -z "$found" ]; then
		uci add dhcp host >/dev/null
		found=-1
	fi
	uci set dhcp.@host[$found].name="$name"
	uci set dhcp.@host[$found].mac="$mac"
	uci set dhcp.@host[$found].ip="$ip"
	uci commit dhcp
	/etc/init.d/dnsmasq reload >/dev/null 2>&1
	echo ok
	;;

set-alias)
	# set-alias <mac> [<name>]: the app's own name for a device. Kept by MAC
	# on the router, so every copy of the app shows the same name; it does not
	# touch DHCP. An empty name removes it.
	mac=$(echo "$1" | tr 'A-F' 'a-f'); name=$2
	valid_mac "$mac" || { echo "bad mac" >&2; exit 1; }
	case "$name" in *'|'*) echo "name must not contain |" >&2; exit 1 ;; esac
	[ "$(printf '%s' "$name" | tr -d '\000-\037\177')" = "$name" ] || { echo "name must not contain control characters" >&2; exit 1; }
	[ ${#name} -le 96 ] || { echo "name is too long" >&2; exit 1; }
	touch $NAMES
	awk -F'\t' -v m="$mac" '$1 != m' $NAMES > $NAMES.tmp
	[ -n "$name" ] && printf '%s\t%s\n' "$mac" "$name" >> $NAMES.tmp
	mv $NAMES.tmp $NAMES
	echo ok
	;;

forget-device)
	# forget-device <mac|-> <ip>: drop an offline device from everything the
	# router remembers about it: lease, reservation, the app's name, the mDNS
	# cache, and its address in the "direct" list unless another device holds
	# that address now. Refuses while it is online, and while it is blocked:
	# forgetting would let a blocked device back on the internet.
	mac=$(echo "$1" | tr 'A-F' 'a-f'); ip=$2
	[ "$mac" = "-" ] && mac=""
	[ -z "$mac" ] || valid_mac "$mac" || { echo "bad mac" >&2; exit 1; }
	valid_ipv4 "$ip" || { echo "bad ip" >&2; exit 1; }
	if grep -qxF "$ip" $BLOCK_LIST 2>/dev/null || { [ -n "$mac" ] && grep -qxF "$mac" $BLOCK_MACS 2>/dev/null; }; then
		echo "device is blocked: turn its internet back on first" >&2; exit 1
	fi
	if [ -n "$mac" ]; then
		mac_online "$mac" && { echo "device is online" >&2; exit 1; }
	elif ip -4 neigh show "$ip" dev br-lan | grep -qE 'REACHABLE|DELAY|PROBE'; then
		echo "device is online" >&2; exit 1
	fi
	removed=""
	if [ -n "$mac" ]; then
		i=0; dirty=0
		while uci -q get dhcp.@host[$i] >/dev/null 2>&1; do
			if [ "$(uci -q get dhcp.@host[$i].mac | awk '{print tolower($1)}')" = "$mac" ]; then
				uci delete dhcp.@host[$i]; dirty=1; removed="$removed reservation"
			else
				i=$((i + 1))
			fi
		done
		[ $dirty = 1 ] && uci commit dhcp
		# dnsmasq keeps leases in memory and only reads the file on start.
		_LEASES=${PILOT_DHCP_LEASES:-/tmp/dhcp.leases}
		if awk -v m="$mac" 'tolower($2)==m {f=1} END {exit !f}' "$_LEASES" 2>/dev/null; then
			/etc/init.d/dnsmasq stop >/dev/null 2>&1
			awk -v m="$mac" 'tolower($2)!=m' "$_LEASES" > "${_LEASES}.tmp" && mv "${_LEASES}.tmp" "$_LEASES"
			/etc/init.d/dnsmasq start >/dev/null 2>&1
			removed="$removed lease"
		elif [ $dirty = 1 ]; then
			/etc/init.d/dnsmasq reload >/dev/null 2>&1
		fi
		if [ -f $NAMES ] && awk -F'\t' -v m="$mac" '$1==m {f=1} END {exit !f}' $NAMES; then
			awk -F'\t' -v m="$mac" '$1 != m' $NAMES > $NAMES.tmp && mv $NAMES.tmp $NAMES
			removed="$removed name"
		fi
		[ -f $MDNS_CACHE ] && awk -F'\t' -v m="$mac" '$1 != m' $MDNS_CACHE > $MDNS_CACHE.tmp && mv $MDNS_CACHE.tmp $MDNS_CACHE
	fi
	F=/etc/hotplug.d/iface/30-pc-bypass
	if [ -f "$F" ]; then
		BY=$(_pilot_extract_bypass_ips "$F")
		other=$(mac_of_ip "$ip")
		case " $BY " in *" $ip "*)
			if [ -z "$other" ] || [ "$other" = "$mac" ]; then
				NEW=""
				for x in $BY; do [ "$x" != "$ip" ] && NEW="$NEW$x "; done
				if sed "s|^[[:space:]]*BYPASS_IPS=.*|BYPASS_IPS=\"$NEW\"|" "$F" > "$F.tmp" && mv "$F.tmp" "$F"; then
					ip rule del from $ip/32 table 200 2>/dev/null
					ip rule del from $ip table 200 2>/dev/null
					removed="$removed direct"
				else
					rm -f "$F.tmp"
				fi
			else
				removed="$removed direct-kept"
			fi
			;;
		esac
	fi
	echo "ok removed=${removed# }"
	;;

set-bypass)
	ip=$1
	mode=$2
	F=/etc/hotplug.d/iface/30-pc-bypass
	valid_ipv4 "$ip" || { echo "bad ip" >&2; exit 1; }
	case "$mode" in on|off) ;; *) echo "mode must be on or off" >&2; exit 1 ;; esac
	if [ ! -f "$F" ]; then
		if [ "$mode" = on ]; then
			ensure_bypass_hook || { echo "could not create bypass file" >&2; exit 1; }
		else
			echo "bypass file missing" >&2
			exit 1
		fi
	fi
	grep -qE '^[[:space:]]*BYPASS_IPS=' "$F" || { echo "BYPASS_IPS line missing" >&2; exit 1; }
	BY=$(_pilot_extract_bypass_ips "$F")
	case " $BY " in
		*" $ip "*) had_in_file=1 ;;
		*) had_in_file=0 ;;
	esac
	NEW=""
	for x in $BY; do [ "$x" != "$ip" ] && NEW="$NEW$x "; done
	[ "$mode" = on ] && NEW="$NEW$ip "
	rollback_bypass_rule() {
		ip rule del from $ip/32 table 200 2>/dev/null
		ip rule del from $ip table 200 2>/dev/null
		[ "$had_in_file" = 1 ] && ip rule add from $ip/32 table 200 priority 100 2>/dev/null || true
	}
	if [ "$mode" = on ]; then
		_bw=$(wan_ifstatus 2>/dev/null || true)
		_br=${_bw#*|}
		_bdev=${_br%%|*}; _br=${_br#*|}
		_bgw=${_br%%|*}
		if valid_ifname "$_bdev" && valid_ipv4 "$_bgw"; then
			ip route replace table 200 default via "$_bgw" dev "$_bdev" 2>/dev/null || true
		fi
	fi
	# iproute2 prints a host route as "from 192.0.2.8" and omits /32.
	# BusyBox often keeps the suffix. Both are the same rule.
	ip rule del from $ip/32 table 200 2>/dev/null
	ip rule del from $ip table 200 2>/dev/null
	if [ "$mode" = on ]; then
		# "File exists" is fine: the following read is what decides success.
		ip rule add from $ip/32 table 200 priority 100 2>/dev/null || true
	fi
	if ip rule show 2>/dev/null | awk -v ip="$ip" '
		{
			for (i = 1; i <= NF; i++) if ($i == "from") {
				a = $(i + 1)
				sub("/32$", "", a)
				if (a == ip) found = 1
			}
		}
		END { exit !found }
	'; then has_rule=1; else has_rule=0; fi
	if [ "$mode" = on ] && [ "$has_rule" != 1 ]; then
		[ "$had_in_file" = 1 ] && ip rule add from $ip/32 table 200 priority 100 2>/dev/null || true
		echo "ip rule missing for $ip" >&2
		exit 1
	fi
	if [ "$mode" = off ] && [ "$has_rule" != 0 ]; then
		echo "ip rule still present for $ip" >&2
		exit 1
	fi
	if ! { sed "s|^[[:space:]]*BYPASS_IPS=.*|BYPASS_IPS=\"$NEW\"|" "$F" > "$F.tmp" && mv "$F.tmp" "$F"; }; then
		rm -f "$F.tmp"
		rollback_bypass_rule
		echo "could not write bypass file" >&2
		exit 1
	fi
	BY2=$(_pilot_extract_bypass_ips "$F")
	case " $BY2 " in
		*" $ip "*) in_file=1 ;;
		*) in_file=0 ;;
	esac
	if [ "$mode" = on ] && [ "$in_file" != 1 ]; then
		sed "s|^[[:space:]]*BYPASS_IPS=.*|BYPASS_IPS=\"$BY\"|" "$F" > "$F.tmp" && mv "$F.tmp" "$F" || rm -f "$F.tmp"
		rollback_bypass_rule
		echo "bypass file does not contain $ip" >&2
		exit 1
	fi
	if [ "$mode" = off ] && [ "$in_file" != 0 ]; then
		sed "s|^[[:space:]]*BYPASS_IPS=.*|BYPASS_IPS=\"$BY\"|" "$F" > "$F.tmp" && mv "$F.tmp" "$F" || rm -f "$F.tmp"
		rollback_bypass_rule
		echo "bypass file still contains $ip" >&2
		exit 1
	fi
	ip route flush cache 2>/dev/null
	echo "bypass=$mode dropped=$(drop_flows $ip)"
	;;

domains)
	# direct:<name>  — user list, bypasses the vpn (user-direct.conf + user-direct-ips;
	#                  the older hand-made bypass-vpn-domains.conf is shown too)
	# vpn:<name>     — user list, forced through the vpn (user-vpn.conf + user-vpn-ips)
	# builtin:<name> — router exceptions (direct-psn.conf + builtin-direct-ips)
	# zone_file:<name>|<target>|<count>|<active>
	#                — one IP-prefix file, whatever its name. Count and whether
	#                  an nft set marks those prefixes. Subnet lines are not printed.
	# name_file:<name>|<target>|<count>|<active>
	#                — one domain file. Names are not printed.
	_dom_cdir=$(dnsmasq_confdir)
	_dom_emit() {
		_de_pfx=$1; shift
		{
			for _de_f in "$@"; do
				[ -f "$_de_f" ] || continue
				case "$_de_f" in
					*.conf)
						awk -F'/' '
							/^(#fullvpn#)*(server|nftset)=\// {
								for (i = 2; i < NF; i++) {
									if (index($i, "#") > 0) break
									if ($i != "" && !seen[$i]++) print $i
								}
							}
						' "$_de_f" 2>/dev/null
						;;
					*) cat "$_de_f" 2>/dev/null ;;
				esac
			done
		} | awk -v p="$_de_pfx" 'NF && !seen[$0]++ {print p $0}'
	}
	_dom_emit "direct:" \
		"${_dom_cdir}/user-direct.conf" \
		"${_dom_cdir}/bypass-vpn-domains.conf" \
		"$DM_DISABLED_DIR/user-direct.conf" \
		"$DM_DISABLED_DIR/bypass-vpn-domains.conf" \
		"/etc/vpnsplit/user-direct-ips"
	_dom_emit "vpn:" \
		"${_dom_cdir}/user-vpn.conf" \
		"$DM_DISABLED_DIR/user-vpn.conf" \
		"/etc/vpnsplit/user-vpn-ips"
	_dom_emit "builtin:" \
		"${_dom_cdir}/direct-psn.conf" \
		"$DM_DISABLED_DIR/direct-psn.conf" \
		"/etc/vpnsplit/builtin-direct-ips"
	if [ -d /etc/vpnsplit/rule-sources ]; then
		_dm_noglob=0
		case "$-" in *f*) _dm_noglob=1 ;; esac
		set +f
		for _sf in /etc/vpnsplit/rule-sources/*.src; do
			[ -f "$_sf" ] || continue
			_sid=$(basename "$_sf" .src)
			case "$_sid" in -*|""|*[!A-Za-z0-9_.-]*) continue ;; esac
			while IFS= read -r _sl || [ -n "$_sl" ]; do
				case "$_sl" in
					meta\|*) printf 'source_meta:%s|%s\n' "$_sid" "${_sl#meta|}" ;;
					entry\|*) printf 'source_entry:%s|%s\n' "$_sid" "${_sl#entry|}" ;;
				esac
			done < "$_sf"
		done
		[ "$_dm_noglob" = 1 ] && set -f || set +f
	fi
	# Prefix files and name files are separate from the per-entry lists above.
	# Report each file once. Do not echo its lines.
	report_prefix_files
	report_name_files
	dnsmasq_supports_nftset && echo "dnsmasq_nftset=1" || echo "dnsmasq_nftset=0"
	dnsmasq_domain_rules_disabled && echo "domain_rules_disabled=1" || echo "domain_rules_disabled=0"
	;;

zone-lines)
	_zl_name=$1
	prefix_name_ok "$_zl_name" || { echo "bad name" >&2; exit 1; }
	if [ -f "/etc/vpnsplit/prefix-files/$_zl_name" ]; then
		_zl_file="/etc/vpnsplit/prefix-files/$_zl_name"
	elif [ -f "/etc/vpnsplit/$_zl_name" ]; then
		_zl_file="/etc/vpnsplit/$_zl_name"
	else
		echo "missing file" >&2
		exit 1
	fi
	prefix_file_info "$_zl_file" >/dev/null || { echo "not a prefix file" >&2; exit 1; }
	awk 'NF && $0 !~ /^#/ { sub(/\r$/, ""); print }' "$_zl_file"
	;;

zone-put)
	# zone-put <name> <direct|vpn>
	# stdin: one IPv4 or IPv4/CIDR per line, then `#pilot-end <count>`.
	# A closed stream without that line is not saved.
	_zp_name=$1
	_zp_target=$2
	prefix_name_ok "$_zp_name" || { echo "bad name" >&2; exit 1; }
	case "$_zp_target" in
		direct|vpn) ;;
		*) echo "bad target" >&2; exit 1 ;;
	esac
	_zp_old_umask=$(umask)
	umask 077
	mkdir -p /etc/vpnsplit/prefix-files || { umask "$_zp_old_umask"; echo "cannot create prefix directory" >&2; exit 1; }
	_zp_tmp=$(mktemp /tmp/pilot-pf.XXXXXX) || { umask "$_zp_old_umask"; echo "cannot write prefix file" >&2; exit 1; }
	_zp_n=0
	_zp_end=0
	_zp_expect=
	while IFS= read -r _zp_line || [ -n "$_zp_line" ]; do
		_zp_line=$(printf '%s' "$_zp_line" | tr -d '\r')
		[ -z "$_zp_line" ] && continue
		case "$_zp_line" in
			"#pilot-end "[0-9]*)
				_zp_expect=${_zp_line#"#pilot-end "}
				_zp_end=1
				break
				;;
		esac
		_zp_hash=$(printf '%s' "$_zp_line" | cut -c1)
		[ "$_zp_hash" = "#" ] && continue
		if ! prefix_line_ok "$_zp_line"; then
			rm -f "$_zp_tmp"
			umask "$_zp_old_umask"
			echo "bad prefix" >&2
			exit 1
		fi
		_zp_n=$((_zp_n + 1))
		if [ "$_zp_n" -gt 50000 ]; then
			rm -f "$_zp_tmp"
			umask "$_zp_old_umask"
			echo "too many prefixes" >&2
			exit 1
		fi
		printf '%s\n' "$_zp_line" >> "$_zp_tmp"
	done
	case "$_zp_expect" in
		''|*[!0-9]*) _zp_end=0 ;;
	esac
	if [ "$_zp_end" != 1 ] || [ "$_zp_expect" -ne "$_zp_n" ]; then
		rm -f "$_zp_tmp"
		umask "$_zp_old_umask"
		echo "incomplete list" >&2
		exit 1
	fi
	if [ "$_zp_n" -eq 0 ]; then
		rm -f "$_zp_tmp"
		umask "$_zp_old_umask"
		echo "empty prefix file" >&2
		exit 1
	fi
	_zp_set=$(prefix_set_name "$_zp_name")
	if ! acquire_prefix_lock 10; then
		rm -f "$_zp_tmp"
		umask "$_zp_old_umask"
		echo "prefix lock busy" >&2
		exit 1
	fi
	mv -f "$_zp_tmp" "/etc/vpnsplit/prefix-files/$_zp_name" || { release_prefix_lock; umask "$_zp_old_umask"; echo "cannot store prefix file" >&2; exit 1; }
	chmod 600 "/etc/vpnsplit/prefix-files/$_zp_name"
	printf 'target=%s\nset=%s\n' "$_zp_target" "$_zp_set" > "/etc/vpnsplit/prefix-files/${_zp_name}.meta"
	chmod 600 "/etc/vpnsplit/prefix-files/${_zp_name}.meta"
	umask "$_zp_old_umask"
	if ! ensure_nft_split_sets; then
		release_prefix_lock
		echo "nft rejected the split sets" >&2
		exit 1
	fi
	if ! prefix_apply_nft "/etc/vpnsplit/prefix-files/$_zp_name" "$_zp_target" "$_zp_set"; then
		release_prefix_lock
		echo "nft rejected the prefix file" >&2
		exit 1
	fi
	if ! prefix_direct_rules_last; then
		release_prefix_lock
		echo "nft rejected the direct prefix order" >&2
		exit 1
	fi
	release_prefix_lock
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; exit 1; }
		drop_lan_flows
	fi
	echo "ok name=$_zp_name count=$_zp_n set=$_zp_set"
	;;

zone-del)
	_zd_name=$1
	prefix_name_ok "$_zd_name" || { echo "bad name" >&2; exit 1; }
	if ! acquire_prefix_lock 10; then
		echo "prefix lock busy" >&2
		exit 1
	fi
	_zd_file=""
	if [ -f "/etc/vpnsplit/prefix-files/$_zd_name" ]; then
		_zd_file="/etc/vpnsplit/prefix-files/$_zd_name"
	elif [ -f "/etc/vpnsplit/$_zd_name" ]; then
		_zd_file="/etc/vpnsplit/$_zd_name"
	else
		release_prefix_lock
		echo "missing file" >&2
		exit 1
	fi
	_zd_info=$(prefix_file_info "$_zd_file") || { release_prefix_lock; echo "not a prefix file" >&2; exit 1; }
	_zd_sample=${_zd_info#*|}
	_zd_set=""
	if [ -f "/etc/vpnsplit/prefix-files/${_zd_name}.meta" ]; then
		_zd_set=$(sed -n 's/^set=//p' "/etc/vpnsplit/prefix-files/${_zd_name}.meta" | head -n 1)
	fi
	_zd_legacy=0
	[ "$_zd_file" = "/etc/vpnsplit/$_zd_name" ] && _zd_legacy=1
	for _set in $_zd_set $(prefix_mark_sets 2>/dev/null); do
		case "$_set" in
			""|direct4|vpn4) continue ;;
			-*|*[!A-Za-z0-9_]*) continue ;;
		esac
		_zd_drop=0
		if [ -n "$_zd_set" ] && [ "$_set" = "$_zd_set" ]; then
			_zd_drop=1
		elif [ "$_zd_legacy" = 1 ] && prefix_set_has "$_set" "$_zd_sample"; then
			_zd_drop=1
		fi
		if [ "$_zd_drop" = 1 ]; then
			prefix_drop_set_rules "$_set"
			nft delete set inet fw4 "$_set" >/dev/null 2>&1 || true
		fi
	done
	rm -f "$_zd_file" "/etc/vpnsplit/prefix-files/${_zd_name}.meta"
	release_prefix_lock
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; exit 1; }
		drop_lan_flows
	fi
	echo "ok name=$_zd_name"
	;;

name-lines)
	_nl_name=$1
	prefix_name_ok "$_nl_name" || { echo "bad name" >&2; exit 1; }
	_nl_file="/etc/vpnsplit/name-files/$_nl_name"
	[ -f "$_nl_file" ] || { echo "missing file" >&2; exit 1; }
	awk 'NF && $0 !~ /^#/ { sub(/\r$/, ""); print }' "$_nl_file"
	;;

name-put)
	# name-put <name> <direct|vpn>
	# stdin: one domain per line, then `#pilot-end <count>`.
	# A closed stream without that line is not saved.
	_np_name=$1
	_np_target=$2
	prefix_name_ok "$_np_name" || { echo "bad name" >&2; exit 1; }
	case "$_np_target" in
		direct|vpn) ;;
		*) echo "bad target" >&2; exit 1 ;;
	esac
	if ! dnsmasq_supports_nftset; then
		echo "dnsmasq does not support nftset; install dnsmasq-full" >&2
		exit 1
	fi
	_np_old_umask=$(umask)
	umask 077
	mkdir -p /etc/vpnsplit/name-files || { umask "$_np_old_umask"; echo "cannot create name directory" >&2; exit 1; }
	_np_tmp=$(mktemp /tmp/pilot-nf.XXXXXX) || { umask "$_np_old_umask"; echo "cannot write name file" >&2; exit 1; }
	_np_n=0
	_np_end=0
	_np_expect=
	while IFS= read -r _np_line || [ -n "$_np_line" ]; do
		_np_line=$(printf '%s' "$_np_line" | tr -d '\r')
		[ -z "$_np_line" ] && continue
		case "$_np_line" in
			"#pilot-end "[0-9]*)
				_np_expect=${_np_line#"#pilot-end "}
				_np_end=1
				break
				;;
		esac
		_np_hash=$(printf '%s' "$_np_line" | cut -c1)
		[ "$_np_hash" = "#" ] && continue
		if ! name_line_ok "$_np_line"; then
			rm -f "$_np_tmp"
			umask "$_np_old_umask"
			echo "bad name line" >&2
			exit 1
		fi
		_np_n=$((_np_n + 1))
		if [ "$_np_n" -gt 50000 ]; then
			rm -f "$_np_tmp"
			umask "$_np_old_umask"
			echo "too many names" >&2
			exit 1
		fi
		printf '%s\n' "$_np_line" >> "$_np_tmp"
	done
	case "$_np_expect" in
		''|*[!0-9]*) _np_end=0 ;;
	esac
	if [ "$_np_end" != 1 ] || [ "$_np_expect" -ne "$_np_n" ]; then
		rm -f "$_np_tmp"
		umask "$_np_old_umask"
		echo "incomplete list" >&2
		exit 1
	fi
	if [ "$_np_n" -eq 0 ]; then
		rm -f "$_np_tmp"
		umask "$_np_old_umask"
		echo "empty name file" >&2
		exit 1
	fi
	_np_prev_confdir=$(uci -q get dhcp.@dnsmasq[0].confdir 2>/dev/null || true)
	_np_confdir_set=0
	_np_confdir_created=0
	if [ -n "$_np_prev_confdir" ]; then
		_np_confdir=${_np_prev_confdir%/}
	else
		_np_confdir=/etc/dnsmasq.d
	fi
	if [ ! -d "$_np_confdir" ]; then
		mkdir -p "$_np_confdir" || { rm -f "$_np_tmp"; umask "$_np_old_umask"; echo "cannot create dnsmasq confdir" >&2; exit 1; }
		chmod 755 "$_np_confdir" 2>/dev/null || true
		_np_confdir_created=1
	fi
	if [ -z "$_np_prev_confdir" ]; then
		if ! uci set dhcp.@dnsmasq[0].confdir="$_np_confdir" >/dev/null 2>&1 || ! uci commit dhcp >/dev/null 2>&1; then
			uci -q revert dhcp 2>/dev/null || true
			[ "$_np_confdir_created" = 1 ] && rmdir "$_np_confdir" 2>/dev/null || true
			rm -f "$_np_tmp"
			umask "$_np_old_umask"
			echo "cannot set dnsmasq confdir" >&2
			exit 1
		fi
		_np_confdir_set=1
	fi
	_np_conf="${_np_confdir}/pilot-name-${_np_name}.conf"
	_np_bak=$(mktemp /tmp/pilot-nf.XXXXXX) || {
		if [ "$_np_confdir_set" = 1 ]; then
			uci -q delete dhcp.@dnsmasq[0].confdir 2>/dev/null || true
			uci commit dhcp >/dev/null 2>&1 || true
		fi
		[ "$_np_confdir_created" = 1 ] && rmdir "$_np_confdir" 2>/dev/null || true
		rm -f "$_np_tmp"
		umask "$_np_old_umask"
		echo "cannot write name file" >&2
		exit 1
	}
	if [ -f "$_np_conf" ]; then
		cp "$_np_conf" "$_np_bak" || {
			if [ "$_np_confdir_set" = 1 ]; then
				uci -q delete dhcp.@dnsmasq[0].confdir 2>/dev/null || true
				uci commit dhcp >/dev/null 2>&1 || true
			fi
			[ "$_np_confdir_created" = 1 ] && rmdir "$_np_confdir" 2>/dev/null || true
			rm -f "$_np_tmp" "$_np_bak"
			umask "$_np_old_umask"
			echo "cannot keep the previous name file" >&2
			exit 1
		}
	fi
	mv -f "$_np_tmp" "/etc/vpnsplit/name-files/$_np_name" || {
		if [ "$_np_confdir_set" = 1 ]; then
			uci -q delete dhcp.@dnsmasq[0].confdir 2>/dev/null || true
			uci commit dhcp >/dev/null 2>&1 || true
		fi
		[ "$_np_confdir_created" = 1 ] && rmdir "$_np_confdir" 2>/dev/null || true
		rm -f "$_np_bak"
		umask "$_np_old_umask"
		echo "cannot store name file" >&2
		exit 1
	}
	chmod 600 "/etc/vpnsplit/name-files/$_np_name"
	printf 'target=%s\n' "$_np_target" > "/etc/vpnsplit/name-files/${_np_name}.meta"
	chmod 600 "/etc/vpnsplit/name-files/${_np_name}.meta"
	if ! name_write_conf "/etc/vpnsplit/name-files/$_np_name" "$_np_target" "$_np_conf"; then
		rm -f "$_np_conf" "$_np_bak" "/etc/vpnsplit/name-files/$_np_name" "/etc/vpnsplit/name-files/${_np_name}.meta"
		if [ "$_np_confdir_set" = 1 ]; then
			uci -q delete dhcp.@dnsmasq[0].confdir 2>/dev/null || true
			uci commit dhcp >/dev/null 2>&1 || true
		fi
		[ "$_np_confdir_created" = 1 ] && rmdir "$_np_confdir" 2>/dev/null || true
		umask "$_np_old_umask"
		echo "cannot write dnsmasq name file" >&2
		exit 1
	fi
	chmod 600 "$_np_conf"
	umask "$_np_old_umask"
	if ! ensure_nft_split_sets || ! dnsmasq --test >/dev/null 2>&1 || ! /etc/init.d/dnsmasq restart >/dev/null 2>&1; then
		if [ -s "$_np_bak" ]; then
			mv -f "$_np_bak" "$_np_conf"
		else
			rm -f "$_np_conf" "$_np_bak"
		fi
		if [ "$_np_confdir_set" = 1 ]; then
			uci -q delete dhcp.@dnsmasq[0].confdir 2>/dev/null || true
			uci commit dhcp >/dev/null 2>&1 || true
		fi
		[ "$_np_confdir_created" = 1 ] && rmdir "$_np_confdir" 2>/dev/null || true
		/etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
		echo "dnsmasq rejected the name file" >&2
		exit 1
	fi
	rm -f "$_np_bak"
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; exit 1; }
		drop_lan_flows
	fi
	echo "ok name=$_np_name count=$_np_n"
	;;

name-del)
	_nd_name=$1
	prefix_name_ok "$_nd_name" || { echo "bad name" >&2; exit 1; }
	_nd_file="/etc/vpnsplit/name-files/$_nd_name"
	[ -f "$_nd_file" ] || { echo "missing file" >&2; exit 1; }
	_nd_cdir=$(dnsmasq_confdir)
	rm -f "$_nd_file" "/etc/vpnsplit/name-files/${_nd_name}.meta" "${_nd_cdir}/pilot-name-${_nd_name}.conf" "$DM_DISABLED_DIR/pilot-name-${_nd_name}.conf"
	if [ -d "$DM_DISABLED_DIR" ]; then
		_nd_left=0
		for _nd_sf in "$DM_DISABLED_DIR"/*.conf; do
			[ -f "$_nd_sf" ] && { _nd_left=1; break; }
		done
		if [ "$_nd_left" = 0 ]; then
			rm -f "$DM_DISABLED_FLAG"
			rmdir "$DM_DISABLED_DIR" 2>/dev/null || true
		fi
	fi
	/etc/init.d/dnsmasq restart >/dev/null 2>&1 || { echo "dnsmasq restart failed" >&2; exit 1; }
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; exit 1; }
		drop_lan_flows
	fi
	echo "ok name=$_nd_name"
	;;

pkg-status)
	_ps_mgr=$(pkg_manager)
	echo "manager=$_ps_mgr"
	[ "$_ps_mgr" = none ] && exit 0
	for _ps_pkg in kmod-amneziawg amneziawg-tools luci-proto-amneziawg amneziawg xray-core kmod-tun adblock-fast banip https-dns-proxy ppp-mod-pptp kmod-gre kmod-nf-nathelper-pptp xl2tpd dnsmasq-full; do
		pkg_report_one "$_ps_pkg" "$_ps_mgr"
	done
	;;

dnsmasq-install)
	# dnsmasq-install <check|download|swap|verify|rollback>
	# Safely replaces dnsmasq with dnsmasq-full while keeping /etc/config/dhcp
	# and offline rollback packages so the router never loses DNS/DHCP.
	_di_step=${1:-}
	_di_mgr=$(pkg_manager)
	case "$_di_step" in
		check)
			if dnsmasq_supports_nftset && { [ ! -x "$DM_INIT" ] || { "$DM_INIT" enabled >/dev/null 2>&1 && dnsmasq_wait_running; }; }; then
				reconcile_dnsmasq_nftset
				echo "ok already_supported=1 running=1 enabled=1"
				exit 0
			fi
			[ "$_di_mgr" != none ] || { echo "step=check: package manager not found" >&2; exit 1; }
			_di_root="${PILOT_DNSMASQ_DF_ROOT:-/overlay}"
			[ -d "$_di_root" ] || _di_root=/
			_di_free=$(dnsmasq_dir_free_kb "$_di_root")
			case "$_di_free" in
				""|*[!0-9]*) _di_free=0 ;;
			esac
			if [ "$_di_free" -lt 1536 ] 2>/dev/null; then
				echo "step=check: insufficient space on $_di_root (${_di_free} KB free, need 1536 KB)" >&2
				exit 1
			fi
			_di_tmp_root="${PILOT_DNSMASQ_TMP_ROOT:-/tmp}"
			_di_tmp_free=$(dnsmasq_dir_free_kb "$_di_tmp_root")
			case "$_di_tmp_free" in
				""|*[!0-9]*) _di_tmp_free=0 ;;
			esac
			if [ "$_di_tmp_free" -lt 1536 ] 2>/dev/null; then
				echo "step=check: insufficient space in /tmp (${_di_tmp_free} KB free, need 1536 KB)" >&2
				exit 1
			fi
			case "$_di_mgr" in
				opkg)
					opkg update >/dev/null 2>&1 || { echo "step=check: opkg update failed" >&2; exit 1; }
					opkg info dnsmasq-full 2>/dev/null | grep -q '^Package:[[:space:]]*dnsmasq-full$' || { echo "step=check: dnsmasq-full not found in repository" >&2; exit 1; }
					;;
				apk)
					apk update >/dev/null 2>&1 || { echo "step=check: apk update failed" >&2; exit 1; }
					if ! apk search -e dnsmasq-full 2>/dev/null | grep -q 'dnsmasq-full' && ! apk list -a dnsmasq-full 2>/dev/null | grep -q 'dnsmasq-full'; then
						echo "step=check: dnsmasq-full not found in repository" >&2
						exit 1
					fi
					;;
			esac
			echo "ok step=check manager=$_di_mgr"
			;;
		download)
			[ "$_di_mgr" != none ] || { echo "step=download: package manager not found" >&2; exit 1; }
			_di_umask=$(umask)
			umask 077
			rm -rf "$DM_DL_DIR" "$DM_BAK_DIR"
			mkdir -p "$DM_DL_DIR" "$DM_BAK_DIR/pkg" || { umask "$_di_umask"; echo "step=download: cannot create cache dir" >&2; exit 1; }
			if [ -f "$DM_ETC_DHCP" ]; then
				cp -f "$DM_ETC_DHCP" "$DM_BAK_DIR/dhcp.cfg" || { umask "$_di_umask"; echo "step=download: cannot backup dhcp config" >&2; exit 1; }
			fi
			if [ -f "$DM_ETC_CONF" ]; then
				cp -f "$DM_ETC_CONF" "$DM_BAK_DIR/dnsmasq.conf" || true
			fi
			umask "$_di_umask"
			_di_noglob=0
			case "$-" in *f*) _di_noglob=1 ;; esac
			set +f
			case "$_di_mgr" in
				opkg)
					(cd "$DM_DL_DIR" && opkg install --download-only --cache "$DM_DL_DIR" dnsmasq-full >/dev/null 2>&1) || \
					(cd "$DM_DL_DIR" && opkg download dnsmasq-full >/dev/null 2>&1) || true
					if ! ls "$DM_DL_DIR"/*dnsmasq-full*.ipk >/dev/null 2>&1; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=download: failed to download dnsmasq-full" >&2
						exit 1
					fi
						if ! (cd "$DM_BAK_DIR/pkg" && opkg download dnsmasq >/dev/null 2>&1) || ! ls "$DM_BAK_DIR/pkg"/*.ipk >/dev/null 2>&1; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=download: missing dnsmasq rollback package" >&2
						exit 1
					fi
					;;
				apk)
					apk fetch -R -o "$DM_DL_DIR" dnsmasq-full >/dev/null 2>&1 || \
					apk fetch -o "$DM_DL_DIR" dnsmasq-full >/dev/null 2>&1 || true
					if ! ls "$DM_DL_DIR"/*dnsmasq-full*.apk >/dev/null 2>&1; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=download: failed to download dnsmasq-full" >&2
						exit 1
					fi
					if ! apk fetch -R -o "$DM_BAK_DIR/pkg" dnsmasq >/dev/null 2>&1 && ! apk fetch -o "$DM_BAK_DIR/pkg" dnsmasq >/dev/null 2>&1 || ! ls "$DM_BAK_DIR/pkg"/*.apk >/dev/null 2>&1; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=download: missing dnsmasq rollback package" >&2
						exit 1
					fi
					;;
			esac
			[ "$_di_noglob" = 1 ] && set -f || set +f
			echo "ok step=download manager=$_di_mgr"
			;;
		swap)
			[ "$_di_mgr" != none ] || { echo "step=swap: package manager not found" >&2; exit 1; }
			[ -d "$DM_DL_DIR" ] || { echo "step=swap: missing downloaded package" >&2; exit 1; }
			_di_noglob=0
			case "$-" in *f*) _di_noglob=1 ;; esac
			set +f
			case "$_di_mgr" in
				opkg)
					if ! dnsmasq_has_pkg_file "$DM_DL_DIR" "*dnsmasq-full*.ipk"; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=swap: missing downloaded dnsmasq-full ipk" >&2
						exit 1
					fi
					if ! dnsmasq_has_pkg_file "$DM_BAK_DIR/pkg" "*.ipk"; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=swap: missing dnsmasq rollback package" >&2
						exit 1
					fi
					dnsmasq_mark_rollback
					if opkg status dnsmasq 2>/dev/null | grep -q '^Status: install ok installed'; then
						if ! opkg remove dnsmasq >/dev/null 2>&1; then
							[ "$_di_noglob" = 1 ] && set -f || set +f
							if dnsmasq_install_restore; then
								rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
							fi
							echo "step=swap: failed to remove dnsmasq" >&2
							exit 1
						fi
					fi
					if ! opkg install --cache "$DM_DL_DIR" dnsmasq-full >/dev/null 2>&1 && ! opkg install "$DM_DL_DIR"/*.ipk >/dev/null 2>&1; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						if dnsmasq_install_restore; then
							rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
						fi
						echo "step=swap: failed to install dnsmasq-full" >&2
						exit 1
					fi
					;;
				apk)
					if ! dnsmasq_has_pkg_file "$DM_DL_DIR" "*dnsmasq-full*.apk"; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=swap: missing downloaded dnsmasq-full apk" >&2
						exit 1
					fi
					if ! dnsmasq_has_pkg_file "$DM_BAK_DIR/pkg" "*.apk"; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						echo "step=swap: missing dnsmasq rollback package" >&2
						exit 1
					fi
					dnsmasq_mark_rollback
					if apk info -e dnsmasq >/dev/null 2>&1; then
						if ! apk del dnsmasq >/dev/null 2>&1; then
							[ "$_di_noglob" = 1 ] && set -f || set +f
							if dnsmasq_install_restore; then
								rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
							fi
							echo "step=swap: failed to remove dnsmasq" >&2
							exit 1
						fi
					fi
					if ! apk add --no-network "$DM_DL_DIR"/*.apk >/dev/null 2>&1 && ! apk add --allow-untrusted "$DM_DL_DIR"/*.apk >/dev/null 2>&1 && ! apk add dnsmasq-full >/dev/null 2>&1; then
						[ "$_di_noglob" = 1 ] && set -f || set +f
						if dnsmasq_install_restore; then
							rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
						fi
						echo "step=swap: failed to install dnsmasq-full" >&2
						exit 1
					fi
					;;
			esac
			[ "$_di_noglob" = 1 ] && set -f || set +f
			dnsmasq_restore_config_files
			if [ -x "$DM_INIT" ]; then
				if ! "$DM_INIT" enable >/dev/null 2>&1; then
					if dnsmasq_install_restore; then
						rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
					fi
					echo "step=swap: dnsmasq enable failed" >&2
					exit 1
				fi
				if ! "$DM_INIT" restart >/dev/null 2>&1; then
					if dnsmasq_install_restore; then
						rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
					fi
					echo "step=swap: dnsmasq restart failed" >&2
					exit 1
				fi
			fi
			echo "ok step=swap"
			;;
		verify)
			if [ -x "$DM_INIT" ] && ! dnsmasq_wait_running; then
				if dnsmasq_install_restore; then
					rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
				fi
				echo "step=verify: dnsmasq is not running after install" >&2
				exit 1
			fi
			if [ -x "$DM_INIT" ] && ! "$DM_INIT" enabled >/dev/null 2>&1; then
				if dnsmasq_install_restore; then
					rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
				fi
				echo "step=verify: dnsmasq autostart is not enabled" >&2
				exit 1
			fi
			if ! dnsmasq_supports_nftset; then
				if dnsmasq_install_restore; then
					rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
				fi
				echo "step=verify: installed dnsmasq does not support nftset" >&2
				exit 1
			fi
			if [ ! -f "$SAFE_DIR/dnsmasq-rollback" ]; then
				rm -rf "$DM_DL_DIR"
			fi
			reconcile_dnsmasq_nftset
			echo "ok step=verify running=1 enabled=1 nftset=1"
			;;
		rollback)
			if ! dnsmasq_install_restore; then
				echo "step=rollback: failed to restore dnsmasq" >&2
				exit 1
			fi
			rm -rf "$DM_DL_DIR" "$DM_BAK_DIR"
			rm -f "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
			echo "ok step=rollback"
			;;
		*)
			echo "bad dnsmasq-install step" >&2
			exit 1
			;;
	esac
	;;

pkg-add)
	# pkg-add <name> [name...]  Install allowlisted packages with the router's manager.
	[ $# -ge 1 ] || { echo "missing package" >&2; exit 1; }
	_pa_mgr=$(pkg_manager)
	[ "$_pa_mgr" = none ] && { echo "no package manager" >&2; exit 1; }
	for _pa_pkg in "$@"; do
		pkg_allowed "$_pa_pkg" || { echo "package not allowed" >&2; exit 1; }
	done
	case "$_pa_mgr" in
		opkg)
			opkg update >/dev/null 2>&1 || { echo "opkg update failed" >&2; exit 1; }
			opkg install "$@" >/dev/null 2>&1 || { echo "opkg install failed" >&2; exit 1; }
			;;
		apk)
			apk update >/dev/null 2>&1 || { echo "apk update failed" >&2; exit 1; }
			apk add "$@" >/dev/null 2>&1 || { echo "apk add failed" >&2; exit 1; }
			;;
	esac
	echo "ok packages=$*"
	;;

set-domains)
	# stdin: lines "direct=<name|ip|cidr>", "vpn=<name|ip|cidr>", optional "builtin_managed=1" + "builtin=<name|ip|cidr>",
	# and optional "sources_managed=1" + "source_meta=<id>|<target>|<kind>|<name>|<ts>" + "source_entry=<id>|<entry>".
	# Domains go to dnsmasq user-{direct,vpn}.conf / direct-psn.conf in <1000-char chunks;
	# IPv4/CIDR go to /etc/vpnsplit/*-ips and nft sets.
	RU_DNS=""
	GLOBAL_DNS=""
	[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf
	[ -n "$RU_DNS" ] || RU_DNS=$(wan_dns)
	[ -n "$GLOBAL_DNS" ] || GLOBAL_DNS=$(vpn_dns)
	ru1=${RU_DNS%% *}
	gl1=${GLOBAL_DNS%% *}
	ensure_backup_dir
	mkdir -p /etc/vpnsplit
	_sd_old_umask=$(umask)
	umask 077
	_sd_work="/tmp/pilot-sd.$$"
	_sd_bak="/tmp/pilot-sd-bak.$$"
	rm -rf "$_sd_work" "$_sd_bak"
	mkdir -p "$_sd_work/src" "$_sd_bak" || { umask "$_sd_old_umask"; exit 1; }
	: > "$_sd_work/dl.dom"
	: > "$_sd_work/vl.dom"
	: > "$_sd_work/bl.dom"
	: > "$_sd_work/dl.ip"
	: > "$_sd_work/vl.ip"
	: > "$_sd_work/bl.ip"
	: > "$_sd_work/flags"

	LC_ALL=C awk -v workdir="$_sd_work" '
		function is_valid_ipv4(ip,    a, n, i) {
			n = split(ip, a, ".")
			if (n != 4) return 0
			for (i = 1; i <= 4; i++) {
				if (a[i] !~ /^[0-9]+$/ || length(a[i]) > 3 || a[i] + 0 > 255) return 0
			}
			return 1
		}
		function is_valid_entry(val,    ip, pfx) {
			if (val == "") return 0
			if (index(val, "/") > 0) {
				if (val !~ /^[0-9.]+\/[0-9]+$/) return 0
				ip = val; sub(/\/.*$/, "", ip)
				pfx = val; sub(/^[^\/]*\//, "", pfx)
				if (pfx == "" || pfx !~ /^[0-9]+$/ || pfx + 0 > 32) return 0
				return is_valid_ipv4(ip) ? 2 : 0
			}
			if (val ~ /^[0-9.]+$/) {
				return is_valid_ipv4(val) ? 2 : 0
			}
			if (val ~ /[^A-Za-z0-9.-]/ || val ~ /^\./ || val ~ /\.$/ || val ~ /^-/ || val ~ /-$/ || index(val, "..") > 0) return 0
			return 1
		}
		{
			raw = $0
			sub(/\r$/, "", raw)
			if (raw == "sources_managed=1") {
				sources_managed = 1
				next
			}
			if (raw ~ /^source_meta=/) {
				sources_managed = 1
				val = substr(raw, 13)
				p1 = index(val, "|"); if (!p1) next
				id = substr(val, 1, p1 - 1); rest = substr(val, p1 + 1)
				p2 = index(rest, "|"); if (!p2) next
				target = substr(rest, 1, p2 - 1); rest = substr(rest, p2 + 1)
				p3 = index(rest, "|"); if (!p3) next
				kind = substr(rest, 1, p3 - 1); rest = substr(rest, p3 + 1)
				# Last "|" separates name from timestamp.
				last_bar = 0
				for (i = length(rest); i >= 1; i--) {
					if (substr(rest, i, 1) == "|") { last_bar = i; break }
				}
				if (!last_bar) next
				name = substr(rest, 1, last_bar - 1)
				ts = substr(rest, last_bar + 1)
				if (id == "" || id ~ /^-/ || index(id, "..") > 0 || id !~ /^[A-Za-z0-9_.-]+$/ || length(id) > 64) next
				if (target != "direct" && target != "vpn") next
				if (kind != "file" && kind != "url" && kind != "text") next
				if (ts == "" || ts ~ /[^0-9]/) ts = "0"
				gsub(/\|/, "", name)
				if (length(name) > 80) name = substr(name, 1, 80)
				if (name == "") name = id
				src_valid[id] = 1
				sf = workdir "/src/" id ".src"
				printf "meta|%s|%s|%s|%s\n", target, kind, name, ts > sf
				close(sf)
				next
			}
			line = raw
			gsub(/[ \t]/, "", line)
			eq = index(line, "=")
			if (!eq) next
			k = substr(line, 1, eq - 1)
			d = substr(line, eq + 1)
			if (k == "builtin_managed" && d == "1") {
				builtin_managed = 1
				next
			}
			se_id = ""
			if (k == "source_entry") {
				bar = index(d, "|")
				if (!bar) next
				se_id = substr(d, 1, bar - 1)
				d = substr(d, bar + 1)
				if (!(se_id in src_valid)) next
			}
			kind_num = is_valid_entry(d)
			if (kind_num == 0) next
			if (k == "direct") {
				if (kind_num == 2) { if (!seen_dip[d]++) print d > (workdir "/dl.ip") }
				else { if (!seen_dd[d]++) print d > (workdir "/dl.dom") }
			} else if (k == "vpn") {
				if (kind_num == 2) { if (!seen_vip[d]++) print d > (workdir "/vl.ip") }
				else { if (!seen_vd[d]++) print d > (workdir "/vl.dom") }
			} else if (k == "builtin") {
				if (kind_num == 2) { if (!seen_bip[d]++) print d > (workdir "/bl.ip") }
				else { if (!seen_bd[d]++) print d > (workdir "/bl.dom") }
			} else if (k == "source_entry") {
				if (cur_src != "" && cur_src != se_id) close(workdir "/src/" cur_src ".src")
				cur_src = se_id
				print "entry|" d >> (workdir "/src/" se_id ".src")
			}
		}
		END {
			if (cur_src != "") close(workdir "/src/" cur_src ".src")
			close(workdir "/dl.ip"); close(workdir "/dl.dom")
			close(workdir "/vl.ip"); close(workdir "/vl.dom")
			close(workdir "/bl.ip"); close(workdir "/bl.dom")
			printf "BUILTIN_MANAGED=%d\nSOURCES_MANAGED=%d\n", builtin_managed + 0, sources_managed + 0 > (workdir "/flags")
			close(workdir "/flags")
		}
	' || { rm -rf "$_sd_work" "$_sd_bak"; umask "$_sd_old_umask"; exit 1; }

	BUILTIN_MANAGED=0
	SOURCES_MANAGED=0
	. "$_sd_work/flags"

	_sd_has_nftset=1
	if ! dnsmasq_supports_nftset; then
		_sd_has_nftset=0
		if [ -s "$_sd_work/dl.dom" ] || [ -s "$_sd_work/vl.dom" ] || { [ "$BUILTIN_MANAGED" = 1 ] && [ -s "$_sd_work/bl.dom" ]; }; then
			rm -rf "$_sd_work" "$_sd_bak"
			umask "$_sd_old_umask"
			echo "dnsmasq does not support nftset; install dnsmasq-full" >&2
			exit 1
		fi
	fi

	_sd_prev_confdir=$(uci -q get dhcp.@dnsmasq[0].confdir 2>/dev/null || true)
	_sd_confdir_set=0
	_sd_confdir_created=0
	if [ -n "$_sd_prev_confdir" ]; then
		_sd_cdir=${_sd_prev_confdir%/}
	else
		_sd_cdir=/etc/dnsmasq.d
	fi
	if [ "$_sd_has_nftset" = 1 ]; then
		if [ ! -d "$_sd_cdir" ]; then
			mkdir -p "$_sd_cdir" || { rm -rf "$_sd_work" "$_sd_bak"; umask "$_sd_old_umask"; echo "cannot create dnsmasq confdir" >&2; exit 1; }
			chmod 755 "$_sd_cdir" 2>/dev/null || true
			_sd_confdir_created=1
		fi
		if [ -z "$_sd_prev_confdir" ]; then
			if ! uci set dhcp.@dnsmasq[0].confdir="$_sd_cdir" >/dev/null 2>&1 || ! uci commit dhcp >/dev/null 2>&1; then
				uci -q revert dhcp 2>/dev/null || true
				[ "$_sd_confdir_created" = 1 ] && rmdir "$_sd_cdir" 2>/dev/null || true
				rm -rf "$_sd_work" "$_sd_bak"
				umask "$_sd_old_umask"
				echo "cannot set dnsmasq confdir" >&2
				exit 1
			fi
			_sd_confdir_set=1
		fi
	fi

	_sd_write_dnsmasq() {
		_out_f="$1"
		_dom_f="$2"
		_dns_ip="$3"
		_nft_set="$4"
		_hdr1="$5"
		_hdr2="$6"
		_line_pfx="$7"
		LC_ALL=C awk -v dns="$_dns_ip" -v nset="$_nft_set" -v h1="$_hdr1" -v h2="$_hdr2" -v lpfx="$_line_pfx" '
			BEGIN {
				if (h1 != "") print h1
				if (h2 != "") print h2
				max_len = 960
				srv_pfx = lpfx "server="
				srv_suf = "/" dns
				nft_pfx = lpfx "nftset="
				nft_suf = "/inet#fw4#" nset
				srv = ""
				nft = ""
			}
			NF && $0 != "" {
				d = $0
				if (dns != "") {
					cand = srv "/" d
					if (srv != "" && length(srv_pfx cand srv_suf) > max_len) {
						print srv_pfx srv srv_suf
						srv = ""
					}
					srv = srv "/" d
				}
				cand_n = nft "/" d
				if (nft != "" && length(nft_pfx cand_n nft_suf) > max_len) {
					print nft_pfx nft nft_suf
					nft = ""
				}
				nft = nft "/" d
			}
			END {
				if (dns != "" && srv != "") print srv_pfx srv srv_suf
				if (nft != "") print nft_pfx nft nft_suf
			}
		' "$_dom_f" > "${_out_f}.tmp.$$" && mv -f "${_out_f}.tmp.$$" "$_out_f"
	}

	# Snapshot existing config files so any validation or restart failure restores cleanly.
	for _bf in \
		"ud:${_sd_cdir}/user-direct.conf" \
		"uv:${_sd_cdir}/user-vpn.conf" \
		"dp:${_sd_cdir}/direct-psn.conf" \
		"bp:${_sd_cdir}/bypass-vpn-domains.conf" \
		"udi:/etc/vpnsplit/user-direct-ips" \
		"uvi:/etc/vpnsplit/user-vpn-ips" \
		"bdi:/etc/vpnsplit/builtin-direct-ips"; do
		_bk=${_bf%%:*}; _bp=${_bf#*:}
		if [ -f "$_bp" ]; then
			cp "$_bp" "$_sd_bak/$_bk"
		else
			: > "$_sd_bak/$_bk.absent"
		fi
	done
	if [ -d /etc/vpnsplit/rule-sources ]; then
		cp -r /etc/vpnsplit/rule-sources "$_sd_bak/rule-sources" 2>/dev/null || true
	else
		: > "$_sd_bak/rule-sources.absent"
	fi

	_sd_restore() {
		for _rf in \
			"ud:${_sd_cdir}/user-direct.conf" \
			"uv:${_sd_cdir}/user-vpn.conf" \
			"dp:${_sd_cdir}/direct-psn.conf" \
			"bp:${_sd_cdir}/bypass-vpn-domains.conf" \
			"udi:/etc/vpnsplit/user-direct-ips" \
			"uvi:/etc/vpnsplit/user-vpn-ips" \
			"bdi:/etc/vpnsplit/builtin-direct-ips"; do
			_rk=${_rf%%:*}; _rp=${_rf#*:}
			if [ -f "$_sd_bak/$_rk" ]; then
				cp "$_sd_bak/$_rk" "$_rp" 2>/dev/null || true
			elif [ -f "$_sd_bak/$_rk.absent" ]; then
				rm -f "$_rp"
			fi
		done
		if [ -d "$_sd_bak/rule-sources" ]; then
			rm -rf /etc/vpnsplit/rule-sources
			cp -r "$_sd_bak/rule-sources" /etc/vpnsplit/rule-sources 2>/dev/null || true
		elif [ -f "$_sd_bak/rule-sources.absent" ]; then
			rm -rf /etc/vpnsplit/rule-sources
		fi
		if [ "$_sd_confdir_set" = 1 ]; then
			uci -q delete dhcp.@dnsmasq[0].confdir 2>/dev/null || true
			uci commit dhcp >/dev/null 2>&1 || true
		fi
		[ "$_sd_confdir_created" = 1 ] && rmdir "$_sd_cdir" 2>/dev/null || true
		nft flush set inet fw4 direct4 2>/dev/null || true
		nft flush set inet fw4 vpn4 2>/dev/null || true
		_r_dir=$(cat /etc/vpnsplit/user-direct-ips /etc/vpnsplit/builtin-direct-ips 2>/dev/null | tr '\n' ' ')
		if [ ! -f "$FULL_NFT" ] && [ -n "$(printf '%s' "$_r_dir" | tr -d ' ')" ]; then
			_r_csv=$(printf '%s' $_r_dir | tr ' ' ',')
			nft add element inet fw4 direct4 "{ $_r_csv }" 2>/dev/null || true
		fi
		_r_vpn=$(cat /etc/vpnsplit/user-vpn-ips 2>/dev/null | tr '\n' ' ')
		if [ -n "$(printf '%s' "$_r_vpn" | tr -d ' ')" ]; then
			_rv_csv=$(printf '%s' $_r_vpn | tr ' ' ',')
			nft add element inet fw4 vpn4 "{ $_rv_csv }" 2>/dev/null || true
		fi
		/etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
	}

	if [ "$SOURCES_MANAGED" = 1 ]; then
		rm -rf /etc/vpnsplit/rule-sources
		mv "$_sd_work/src" /etc/vpnsplit/rule-sources
	fi
	umask "$_sd_old_umask"

	_sd_noglob=0
	case "$-" in *f*) _sd_noglob=1 ;; esac
	set -f
	pfx=""
	[ -f "$FULL_NFT" ] && pfx="#fullvpn#"
	if [ "$_sd_has_nftset" = 1 ]; then
		_sd_write_dnsmasq \
			"${_sd_cdir}/user-direct.conf" \
			"$_sd_work/dl.dom" \
			"$ru1" \
			"direct4" \
			"# Managed by RouterPilot. These names bypass the vpn." \
			"# Resolved through the RU resolver so the answer comes from the provider resolver's vantage point." \
			"$pfx" || { _sd_restore; [ "$_sd_noglob" = 0 ] && set +f; rm -rf "$_sd_work" "$_sd_bak"; umask "$_sd_old_umask"; echo "failed to write direct rules" >&2; exit 1; }
		_sd_write_dnsmasq \
			"${_sd_cdir}/user-vpn.conf" \
			"$_sd_work/vl.dom" \
			"$gl1" \
			"vpn4" \
			"# Managed by RouterPilot. These names are forced through the vpn" \
			"# even if they resolve into local / direct ranges." \
			"" || { _sd_restore; [ "$_sd_noglob" = 0 ] && set +f; rm -rf "$_sd_work" "$_sd_bak"; umask "$_sd_old_umask"; echo "failed to write vpn rules" >&2; exit 1; }
	fi
	mv -f "$_sd_work/dl.ip" /etc/vpnsplit/user-direct-ips
	mv -f "$_sd_work/vl.ip" /etc/vpnsplit/user-vpn-ips
	if [ "$BUILTIN_MANAGED" = 1 ]; then
		if [ "$_sd_has_nftset" = 1 ]; then
			_sd_write_dnsmasq \
				"${_sd_cdir}/direct-psn.conf" \
				"$_sd_work/bl.dom" \
				"$ru1" \
				"direct4" \
				"# Router direct exceptions managed by RouterPilot." \
				"" \
				"$pfx" || { _sd_restore; [ "$_sd_noglob" = 0 ] && set +f; rm -rf "$_sd_work" "$_sd_bak"; umask "$_sd_old_umask"; echo "failed to write builtin rules" >&2; exit 1; }
		fi
		mv -f "$_sd_work/bl.ip" /etc/vpnsplit/builtin-direct-ips
	fi
	[ -f "${_sd_cdir}/bypass-vpn-domains.conf" ] && mv "${_sd_cdir}/bypass-vpn-domains.conf" /root/pilot-backups/bypass-vpn-domains.conf.migrated 2>/dev/null && chmod 600 /root/pilot-backups/bypass-vpn-domains.conf.migrated 2>/dev/null || true

	if command -v dnsmasq >/dev/null 2>&1; then
		if ! dnsmasq --test >/dev/null 2>&1; then
			_sd_restore
			[ "$_sd_noglob" = 0 ] && set +f
			rm -rf "$_sd_work" "$_sd_bak"
			umask "$_sd_old_umask"
			echo "dnsmasq config check failed; previous rules restored" >&2
			exit 1
		fi
	fi

	if ! ensure_nft_split_sets; then
		_sd_restore
		[ "$_sd_noglob" = 0 ] && set +f
		rm -rf "$_sd_work" "$_sd_bak"
		echo "fw4 reload failed; previous rules restored" >&2
		exit 1
	fi
	# Drop cached answers so the new policy applies to the next lookup.
	nft flush set inet fw4 direct4 2>/dev/null
	nft flush set inet fw4 vpn4 2>/dev/null
	_all_direct_ip=$(cat /etc/vpnsplit/user-direct-ips /etc/vpnsplit/builtin-direct-ips 2>/dev/null | tr '\n' ' ')
	if [ ! -f "$FULL_NFT" ] && [ -n "$(printf '%s' "$_all_direct_ip" | tr -d ' ')" ]; then
		_dl_csv=$(echo $_all_direct_ip | tr ' ' ',')
		nft add element inet fw4 direct4 "{ $_dl_csv }" 2>/dev/null || true
	fi
	_all_vpn_ip=$(cat /etc/vpnsplit/user-vpn-ips 2>/dev/null | tr '\n' ' ')
	if [ -n "$(printf '%s' "$_all_vpn_ip" | tr -d ' ')" ]; then
		_vl_csv=$(echo $_all_vpn_ip | tr ' ' ',')
		nft add element inet fw4 vpn4 "{ $_vl_csv }" 2>/dev/null || true
	fi
	[ "$_sd_noglob" = 0 ] && set +f

	if ! /etc/init.d/dnsmasq restart >/dev/null 2>&1; then
		_sd_restore
		rm -rf "$_sd_work" "$_sd_bak"
		echo "dnsmasq restart failed; previous rules restored" >&2
		exit 1
	fi
	_dm_alive=0
	if pidof dnsmasq >/dev/null 2>&1 || pgrep -x dnsmasq >/dev/null 2>&1; then
		_dm_alive=1
	else
		sleep 1
		if pidof dnsmasq >/dev/null 2>&1 || pgrep -x dnsmasq >/dev/null 2>&1; then
			_dm_alive=1
		fi
	fi
	if [ "$_dm_alive" != 1 ]; then
		_sd_restore
		rm -rf "$_sd_work" "$_sd_bak"
		echo "dnsmasq is not running after restart; previous rules restored" >&2
		exit 1
	fi

	rm -rf "$_sd_work" "$_sd_bak"
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null || { echo "tunnel-routes.sh failed" >&2; exit 1; }
		drop_lan_flows
	fi
	echo ok
	[ "$SOURCES_MANAGED" = 1 ] && echo "sources_saved=1"
	;;

dns)
	RU_DNS=""
	GLOBAL_DNS=""
	[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf
	[ -n "$RU_DNS" ] || RU_DNS=$(wan_dns)
	[ -n "$GLOBAL_DNS" ] || GLOBAL_DNS=$(vpn_dns)
	echo "ru=$RU_DNS"
	echo "global=$GLOBAL_DNS"
	echo "redirect53=$(dns53_active)"
	echo "mode=$(cat /tmp/vpnsplit.dns-mode 2>/dev/null)"
	echo "active=$(uci -q get dhcp.@dnsmasq[0].server)"
	;;

set-dns)
	# set-dns; stdin: ru=<ip ip ...>  global=<ip ip ...>  [redirect53=0|1]
	# When redirect53 is present, enable or disable the LAN hijack in
	# /etc/config/firewall and drop /etc/nftables.d/34-pilot-dns53.nft.
	RU=""; GL=""; REDIRECT=""
	[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf
	REDIRECT_SET=0
	while IFS= read -r line; do
		line=$(echo "$line" | tr -d '\r')
		k=${line%%=*}; v=${line#*=}
		v=$(echo "$v" | tr -s ' ,' '  ' | sed 's/^ *//; s/ *$//')
		case "$k" in
		redirect53|redirect)
			REDIRECT_SET=1
			case "$v" in 1|true|on) REDIRECT=1 ;; *) REDIRECT=0 ;; esac
			;;
		ru|global)
			for ip in $v; do
				valid_ipv4 "$ip" || { echo "bad address: $ip" >&2; exit 1; }
			done
			case "$k" in ru) RU=$v ;; global) GL=$v ;; esac
			;;
		esac
	done
	[ -n "$RU" ] || RU=$(wan_dns)
	[ -n "$GL" ] || GL=$(vpn_dns)
	[ -n "$RU" ] || { echo "at least one RU resolver is required" >&2; exit 1; }
	[ -n "$GL" ] || { echo "at least one global resolver is required" >&2; exit 1; }
	ensure_backup_dir
	_dns_bak=""
	if [ -f /etc/vpnsplit/dns.conf ]; then
		_dns_bak="/root/pilot-backups/dns.conf.$(date +%Y%m%d-%H%M%S)"
		cp /etc/vpnsplit/dns.conf "$_dns_bak"
		chmod 600 "$_dns_bak"
	fi
	_sdns_restore_conf() {
		if [ -n "$_dns_bak" ] && [ -f "$_dns_bak" ]; then
			cp -f "$_dns_bak" /etc/vpnsplit/dns.conf
			chmod 600 /etc/vpnsplit/dns.conf
		else
			rm -f /etc/vpnsplit/dns.conf
		fi
	}
	mkdir -p /etc/vpnsplit
	printf 'RU_DNS="%s"\nGLOBAL_DNS="%s"\n' "$RU" "$GL" > /etc/vpnsplit/dns.conf || { _sdns_restore_conf; echo "could not write dns.conf" >&2; exit 1; }
	if [ "$REDIRECT_SET" = 1 ]; then
		if [ "$REDIRECT" = 1 ]; then
			dns53_ensure || { _sdns_restore_conf; echo "could not enable DNS intercept" >&2; exit 1; }
		else
			dns53_disable || { _sdns_restore_conf; echo "could not disable DNS intercept" >&2; exit 1; }
		fi
		dns53_apply || { _sdns_restore_conf; exit 1; }
	fi
	ensure_dns_mode_sh || { _sdns_restore_conf; echo "could not install dns-mode.sh" >&2; exit 1; }
	# Re-pin the resolvers (RU via ISP, global via vpn) and rebuild dnsmasq.
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh </dev/null >/dev/null || { _sdns_restore_conf; echo "tunnel-routes.sh failed" >&2; exit 1; }
	fi
	st=$(read_ifname_file /tmp/vpnsplit.active)
	case "$st" in wan|direct) mode=direct ;; *) mode=tunnel ;; esac
	/etc/vpnsplit/dns-mode.sh "$mode" force </dev/null >/dev/null || { _sdns_restore_conf; echo "dns-mode.sh failed" >&2; exit 1; }
	# User domain lists reference the first resolver of each list; refresh them.
	_nm_cdir=$(dnsmasq_confdir)
	_sdns_has_nftset=0
	dnsmasq_supports_nftset && _sdns_has_nftset=1
	if [ "$_sdns_has_nftset" = 1 ]; then
		_sdns_tgt_dir="$_nm_cdir"
	else
		_sdns_tgt_dir="$DM_DISABLED_DIR"
	fi
	for _dns_up_pair in "${_sdns_tgt_dir}/user-direct.conf:${RU%% *}" "${_sdns_tgt_dir}/user-vpn.conf:${GL%% *}" "${_sdns_tgt_dir}/direct-psn.conf:${RU%% *}"; do
		_du_f=${_dns_up_pair%%:*}; _du_ip=${_dns_up_pair#*:}
		[ -f "$_du_f" ] || continue
		LC_ALL=C awk -v dns="$_du_ip" '
			/^(#fullvpn#)*server=\/.*\/[^\/]*$/ { sub(/\/[^\/]*$/, "/" dns) }
			{ print }
		' "$_du_f" > "$_du_f.tmp.$$" && mv -f "$_du_f.tmp.$$" "$_du_f"
	done
	_sdns_noglob=0
	case "$-" in *f*) _sdns_noglob=1 ;; esac
	set +f
	for _nm_meta in /etc/vpnsplit/name-files/*.meta; do
		[ -f "$_nm_meta" ] || continue
		_nm_b=${_nm_meta##*/}; _nm_b=${_nm_b%.meta}
		_nm_f="/etc/vpnsplit/name-files/$_nm_b"
		[ -f "$_nm_f" ] || continue
		_nm_t=$(sed -n 's/^target=//p' "$_nm_meta" | head -n 1)
		if [ "$_sdns_has_nftset" = 1 ]; then
			_nm_conf="${_nm_cdir}/pilot-name-${_nm_b}.conf"
			case "$_nm_t" in
				vpn) name_write_conf "$_nm_f" vpn "$_nm_conf" "${GL%% *}" || true ;;
				*) name_write_conf "$_nm_f" direct "$_nm_conf" "${RU%% *}" || true ;;
			esac
		else
			_nm_conf="${DM_DISABLED_DIR}/pilot-name-${_nm_b}.conf"
			if [ -f "$_nm_conf" ]; then
				case "$_nm_t" in
					vpn) name_write_conf "$_nm_f" vpn "$_nm_conf" "${GL%% *}" || true ;;
					*) name_write_conf "$_nm_f" direct "$_nm_conf" "${RU%% *}" || true ;;
				esac
			fi
		fi
	done
	[ "$_sdns_noglob" = 1 ] && set -f
	if command -v dnsmasq >/dev/null 2>&1; then
		dnsmasq --test >/dev/null 2>&1 || { _sdns_restore_conf; echo "dnsmasq config check failed" >&2; exit 1; }
	fi
	/etc/init.d/dnsmasq restart </dev/null >/dev/null 2>&1 || { _sdns_restore_conf; echo "dnsmasq restart failed" >&2; exit 1; }
	echo ok
	;;

set-password)
	# stdin: line 1 = current password (empty if none is set),
	#        line 2 = new password (at least 6 characters).
	IFS= read -r old
	IFS= read -r new
	old=$(printf '%s' "$old" | tr -d '\r')
	new=$(printf '%s' "$new" | tr -d '\r')
	hash=$(awk -F: '$1=="root"{print $2}' /etc/shadow)
	if root_has_password; then
		[ -n "$old" ] || { echo "current password required" >&2; exit 1; }
		check_root_pw "$old" "$hash" || { echo "current password is wrong" >&2; exit 1; }
	fi
	[ ${#new} -ge 6 ] || { echo "password shorter than 6 characters" >&2; exit 1; }
	printf '%s\n%s\n' "$new" "$new" | passwd root >/dev/null 2>&1 || { echo "passwd failed" >&2; exit 1; }
	echo "password=1"
	;;

apply-key)
	IF=$1
	CONF=$2
	FORM_MTU=$3
	valid_ifname "$IF" || { echo "bad interface name: $IF" >&2; exit 1; }
	case "$CONF" in /etc/vpnsplit/secrets/*) ;; *) echo "config must be in /etc/vpnsplit/secrets" >&2; exit 1 ;; esac
	case "$CONF" in *..*) echo "path traversal detected" >&2; exit 1 ;; esac
	[ -f "$CONF" ] || { echo "config not found" >&2; exit 1; }
	if [ -n "$FORM_MTU" ]; then
		case "$FORM_MTU" in ""|*[!0-9]*) echo "bad mtu: $FORM_MTU" >&2; exit 1 ;; esac
		if [ "$FORM_MTU" -lt 576 ] 2>/dev/null || [ "$FORM_MTU" -gt 9200 ] 2>/dev/null; then
			echo "bad mtu: $FORM_MTU" >&2; exit 1
		fi
	fi
	CFG=$(parse_awg "$CONF") || { echo "invalid or duplicate config field" >&2; exit 1; }
	ADDR=$(kv Address)
	EP=$(kv Endpoint)
	case "$EP" in
		\[*\]:*)
			EP_HOST=${EP%%\]:*}
			EP_HOST=${EP_HOST#\[}
			EP_PORT=${EP##*:}
			;;
		*)
			EP_HOST=${EP%:*}
			EP_PORT=${EP##*:}
			;;
	esac
	valid_endpoint "$EP" || { echo "Endpoint requires an IPv4, [IPv6] or DNS host and port 1..65535" >&2; exit 1; }
	for item in "$ADDR" "$EP_HOST" "$EP_PORT" "$(kv PrivateKey)" "$(kv PublicKey)" "$(kv Jc)"; do
		[ -n "$item" ] || { echo "config is missing a required field" >&2; exit 1; }
	done
	if [ "$IF" = awg0 ]; then
		VAR=PRIMARY_EP
	elif [ "$IF" = awg1 ]; then
		VAR=BACKUP_EP
	else
		_clean_var=$(printf '%s' "$IF" | tr '[:lower:]' '[:upper:]' | tr '.-' '__')
		VAR="${_clean_var}_EP"
	fi
	ensure_vpn_scripts || { echo "could not install vpn scripts" >&2; exit 1; }
	ROUTES=/etc/vpnsplit/tunnel-routes.sh
	[ -f "$ROUTES" ] || { echo "tunnel-routes.sh not found" >&2; exit 1; }
	ROUTES_TMP=$(mktemp "$ROUTES.XXXXXX") || exit 1
	_ak_routes_bak="$ROUTES_TMP.orig"
	cp "$ROUTES" "$_ak_routes_bak" 2>/dev/null || rm -f "$_ak_routes_bak"
	trap 'rm -f "$ROUTES_TMP" "$_ak_routes_bak"' EXIT
	# A restricted host alphabet plus a shell literal; awk has no sed replacement
	# interpretation. Require an actual assignment before committing network state.
	awk -v name="$VAR" -v host="$EP_HOST" '
		index($0,name "=")==1 {printf "%s=\047%s\047\n", name, host; found=1; next}
		{print} END {if(!found) printf "%s=\047%s\047\n", name, host}
	' "$ROUTES" > "$ROUTES_TMP" || { echo "endpoint assignment not found" >&2; exit 1; }
	[ -n "$(uci -q get "network.$IF")" ] && _ak_had_iface=1 || _ak_had_iface=0
	[ -n "$(uci -q get "network.${IF}_peer")" ] && _ak_had_peer=1 || _ak_had_peer=0
	_ak_rollback() {
		if [ "$_ak_had_iface" = 0 ]; then
			uci -q delete "network.$IF"
			if [ "$_ak_had_peer" = 0 ]; then
				uci -q delete "network.${IF}_peer"
			fi
			uci commit network >/dev/null 2>&1 || true
			[ -f "$_ak_routes_bak" ] && cp "$_ak_routes_bak" "$ROUTES" && chmod 755 "$ROUTES" 2>/dev/null || true
			rm -f /tmp/pilot-tuns.cache
		fi
	}
	save_backup_uci network
	uci set "network.$IF=interface"
	uci set "network.$IF.proto=amneziawg"
	uci_set_safe "network.$IF.private_key" "$(kv PrivateKey)"
	_ak_mtu=$(kv MTU)
	if [ -z "$_ak_mtu" ] && [ -n "$FORM_MTU" ]; then
		_ak_mtu="$FORM_MTU"
	fi
	[ -n "$_ak_mtu" ] || _ak_mtu=1280
	uci set "network.$IF.mtu=$_ak_mtu"
	uci set "network.$IF.defaultroute=0"
	uci set "network.$IF.nohostroute=1"
	_ak_lp=$(kv ListenPort)
	if [ -n "$_ak_lp" ]; then
		uci_set_safe "network.$IF.listen_port" "$_ak_lp"
	else
		uci -q delete "network.$IF.listen_port"
	fi
	uci_set_safe "network.$IF.addresses" "$ADDR"
	uci_set_safe "network.$IF.awg_jc" "$(kv Jc)"
	uci_set_safe "network.$IF.awg_jmin" "$(kv Jmin)"
	uci_set_safe "network.$IF.awg_jmax" "$(kv Jmax)"
	uci_set_safe "network.$IF.awg_s1" "$(kv S1)"
	uci_set_safe "network.$IF.awg_s2" "$(kv S2)"
	uci_set_safe "network.$IF.awg_s3" "$(kv S3)"
	uci_set_safe "network.$IF.awg_s4" "$(kv S4)"
	uci_set_safe "network.$IF.awg_h1" "$(kv H1)"
	uci_set_safe "network.$IF.awg_h2" "$(kv H2)"
	uci_set_safe "network.$IF.awg_h3" "$(kv H3)"
	uci_set_safe "network.$IF.awg_h4" "$(kv H4)"
	for n in 1 2 3 4 5; do
		_val=$(kv "I$n")
		if [ -n "$_val" ]; then
			uci_set_safe "network.$IF.awg_i$n" "$_val"
		else
			uci -q delete "network.$IF.awg_i$n"
		fi
	done
	HPK=$(kv HeaderProtectionKey)
	if [ -n "$HPK" ]; then uci_set_safe "network.$IF.awg_header_protection_key" "$HPK"; else uci -q delete "network.$IF.awg_header_protection_key"; fi
	uci_set_safe "network.$IF.awg_content_padding_addition" "$(kv ContentPaddingAddition)"
	uci_set_safe "network.$IF.awg_rekey_after_time" "$(kv RekeyAfterTime)"
	uci_set_safe "network.$IF.awg_rekey_timeout" "$(kv RekeyTimeout)"
	uci_set_safe "network.$IF.awg_reject_after_time" "$(kv RejectAfterTime)"
	uci_set_safe "network.$IF.awg_keepalive_timeout" "$(kv KeepaliveTimeout)"
	uci_set_safe "network.$IF.awg_max_handshake_attempts" "$(kv MaxHandshakeAttempts)"
	uci set "network.${IF}_peer=amneziawg_$IF"
	uci_set_safe "network.${IF}_peer.public_key" "$(kv PublicKey)"
	PSK=$(kv PresharedKey)
	if [ -n "$PSK" ]; then uci_set_safe "network.${IF}_peer.preshared_key" "$PSK"; else uci -q delete "network.${IF}_peer.preshared_key"; fi
	uci_set_safe "network.${IF}_peer.endpoint_host" "$EP_HOST"
	uci_set_safe "network.${IF}_peer.endpoint_port" "$EP_PORT"
	uci_set_safe "network.${IF}_peer.persistent_keepalive" "$(kv PersistentKeepalive)"
	uci set "network.${IF}_peer.route_allowed_ips=0"
	uci set "network.${IF}_peer.allowed_ips=0.0.0.0/0"
	uci commit network
	chmod 755 "$ROUTES_TMP" && mv "$ROUTES_TMP" "$ROUTES" || { _ak_rollback; exit 1; }
	EXCL=/opt/zapret2/ipset/zapret-hosts-user-exclude.txt
	[ -f "$EXCL" ] && ! printf '%s' "$EP_HOST" | grep -q ':' && ! grep -qFx "$EP_HOST/32" "$EXCL" && printf '%s/32\n' "$EP_HOST" >> "$EXCL"
	_w_info=$(wan_ifstatus 2>/dev/null || true)
	_w_rest=${_w_info#*|}
	_w_dev=${_w_rest%%|*}; _w_rest=${_w_rest#*|}
	_w_gw=${_w_rest%%|*}
	if [ -z "$_w_dev" ] || [ -z "$_w_gw" ]; then
		_w_line=$(ip route show table main 2>/dev/null | awk '$1=="default" && /via/ {gw=""; dv=""; for(i=1;i<=NF;i++){if($i=="via")gw=$(i+1); if($i=="dev")dv=$(i+1)} if(gw!="" && dv!=""){print dv "|" gw; exit}}')
		[ -n "$_w_line" ] && { _w_dev=${_w_line%%|*}; _w_gw=${_w_line#*|}; }
	fi
	if valid_ifname "$_w_dev" && valid_ipv4 "$_w_gw" && ! printf '%s' "$EP_HOST" | grep -q ':'; then
		ip route replace "$EP_HOST/32" via "$_w_gw" dev "$_w_dev" || true
	fi
	ifdown "$IF"
	ifup "$IF" || { _ak_rollback; echo "ifup $IF failed" >&2; exit 1; }
	_ak_forced=$(read_ifname_file /etc/vpnsplit/force)
	_ak_cur=$(read_ifname_file /tmp/vpnsplit.active)
	if [ -z "$_ak_forced" ] && { [ -z "$_ak_cur" ] || [ "$_ak_cur" = "direct" ]; }; then
		echo "$IF" > /tmp/vpnsplit.active
	fi
	wait_vpn_up "$IF" || { _ak_rollback; echo "interface $IF did not come up" >&2; exit 1; }
	sh "$0" probe >/dev/null 2>&1 || true
	now=$(date +%s)
	hs=$(awg show "$IF" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	if [ -z "$hs" ] || [ "$hs" -eq 0 ] 2>/dev/null; then
		hs=$(wg show "$IF" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	fi
	if [ -n "$hs" ] && [ "$hs" -gt 0 ]; then age=$((now - hs)); else age=-1; fi
	echo "hs_age=$age"
	if [ "$age" -ge 0 ] && [ "$age" -lt 180 ]; then echo "handshake=1"; else echo "handshake=0"; fi
	case "$EP_HOST" in
		*:*) echo "endpoint=[$EP_HOST]:$EP_PORT" ;;
		*) echo "endpoint=$EP_HOST:$EP_PORT" ;;
	esac
	echo "address=$ADDR"
	;;

keys)
	# One line per saved config: file|endpoint|address|active_iface|mtime|peer_public_key
	# A config is "active" on a vpn interface when its private key matches uci.
	for f in $SECRETS/*.conf; do
		[ -f "$f" ] || continue
		CFG=$(parse_awg "$f") || continue
		pk=$(kv PrivateKey)
		ep=$(kv Endpoint)
		ad=$(kv Address | tr -d '|')
		pub=$(kv PublicKey)
		valid_endpoint "$ep" || ep="invalid Endpoint"
		act=""
		if [ -n "$pk" ]; then
			for _tun in $(list_vpns); do
				if [ "$pk" = "$(uci -q get "network.$_tun.private_key")" ]; then
					act="${act:+$act,}$_tun"
				fi
			done
		fi
		echo "$(basename "$f")|$ep|$ad|$act|$(date -r "$f" +%s 2>/dev/null)|$pub"
	done
	;;

export-key)
	# export-key <vpn> <name>: write the live uci vpn config as a .conf
	# so it can be picked again later after switching to another key.
	IF=$1
	NAME=$2
	if [ -z "$IF" ] || ! valid_ifname "$IF"; then
		echo "unknown vpn interface: $IF" >&2
		exit 1
	fi
	_known=0
	for _t in $(list_vpns); do
		if [ "$_t" = "$IF" ]; then
			_known=1
			break
		fi
	done
	if [ "$_known" != 1 ]; then
		echo "unknown vpn interface: $IF" >&2
		exit 1
	fi
	case "$NAME" in *[!A-Za-z0-9_.-]*|"") echo "bad name" >&2; exit 1 ;; esac
	[ -n "$(uci -q get "network.$IF.private_key")" ] || { echo "$IF has no key" >&2; exit 1; }
	mkdir -p $SECRETS; chmod 700 $SECRETS
	OUT=$SECRETS/${NAME%.conf}.conf
	umask 077
	{
		echo "[Interface]"
		echo "PrivateKey = $(uci -q get "network.$IF.private_key")"
		echo "Address = $(uci -q get "network.$IF.addresses")"
		echo "Jc = $(uci -q get "network.$IF.awg_jc")"
		v=$(uci -q get "network.$IF.awg_jmin"); [ -n "$v" ] && echo "Jmin = $v"
		v=$(uci -q get "network.$IF.awg_jmax"); [ -n "$v" ] && echo "Jmax = $v"
		for n in 1 2 3 4; do v=$(uci -q get "network.$IF.awg_s$n"); [ -n "$v" ] && echo "S$n = $v"; done
		for n in 1 2 3 4; do v=$(uci -q get "network.$IF.awg_h$n"); [ -n "$v" ] && echo "H$n = $v"; done
		for n in 1 2 3 4 5; do
			v=$(uci -q get "network.$IF.awg_i$n")
			[ -n "$v" ] && echo "I$n = $v"
		done
		hp=$(uci -q get "network.$IF.awg_header_protection_key"); [ -n "$hp" ] && echo "HeaderProtectionKey = $hp"
		for field in ContentPaddingAddition:content_padding_addition RekeyAfterTime:rekey_after_time RekeyTimeout:rekey_timeout RejectAfterTime:reject_after_time KeepaliveTimeout:keepalive_timeout MaxHandshakeAttempts:max_handshake_attempts; do
			value=$(uci -q get "network.$IF.awg_${field#*:}")
			[ -n "$value" ] && printf '%s = %s\n' "${field%%:*}" "$value"
		done
		echo ""
		echo "[Peer]"
		echo "PublicKey = $(uci -q get "network.${IF}_peer.public_key")"
		psk=$(uci -q get "network.${IF}_peer.preshared_key"); [ -n "$psk" ] && echo "PresharedKey = $psk"
		echo "AllowedIPs = 0.0.0.0/0"
		_ex_ep_h=$(uci -q get "network.${IF}_peer.endpoint_host")
		_ex_ep_p=$(uci -q get "network.${IF}_peer.endpoint_port")
		case "$_ex_ep_h" in
			*:*) echo "Endpoint = [$_ex_ep_h]:$_ex_ep_p" ;;
			*) echo "Endpoint = $_ex_ep_h:$_ex_ep_p" ;;
		esac
		ka=$(uci -q get "network.${IF}_peer.persistent_keepalive"); [ -n "$ka" ] && echo "PersistentKeepalive = $ka"
	} > "$OUT"
	echo "$(basename "$OUT")"
	;;

detach-key)
	_dk_if=$1
	valid_ifname "$_dk_if" || { echo "bad interface name: $_dk_if" >&2; exit 1; }
	uci -q get "network.$_dk_if" >/dev/null 2>&1 || { echo "interface $_dk_if not found" >&2; exit 1; }
	save_backup_uci network
	detach_vpn_key "$_dk_if" || { echo "failed to detach $_dk_if" >&2; exit 1; }
	echo "ok"
	;;

delete-key)
	f=$SECRETS/$(basename "$1")
	[ -f "$f" ] || { echo "no such config" >&2; exit 1; }
	_dk_detached=""
	if CFG=$(parse_awg "$f" 2>/dev/null); then
		pk=$(kv PrivateKey)
		if [ -n "$pk" ]; then
			_dk_backed=0
			for IF in $(list_vpns); do
				if [ "$pk" = "$(uci -q get "network.$IF.private_key")" ]; then
					if [ "$_dk_backed" = 0 ]; then
						save_backup_uci network
						_dk_backed=1
					fi
					detach_vpn_key "$IF" || { echo "failed to detach $IF" >&2; exit 1; }
					_dk_detached="${_dk_detached:+$_dk_detached,}$IF"
				fi
			done
		fi
	fi
	rm -f "$f"
	rm -f /tmp/pilot-tuns.cache
	[ -n "$_dk_detached" ] && echo "detached=$_dk_detached"
	echo ok
	;;

restart-vpn)
	IF=$1
	valid_ifname "$IF" || { echo "bad interface" >&2; exit 1; }
	ensure_vpn_scripts || { echo "could not install vpn scripts" >&2; exit 1; }
	if [ "$(vpn_type "$IF")" = xray ]; then
		/etc/init.d/xray restart >/dev/null 2>&1 || { echo "xray restart failed" >&2; exit 1; }
		sh "$0" probe >/dev/null 2>&1 || true
		echo "ok"
		exit 0
	fi
	ifdown "$IF"
	sleep 1
	ifup "$IF" || { echo "ifup $IF failed" >&2; exit 1; }
	wait_vpn_up "$IF" || { echo "interface $IF did not come up" >&2; exit 1; }
	sh "$0" probe >/dev/null 2>&1 || true
	now=$(date +%s)
	hs=$(awg show "$IF" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	if [ -z "$hs" ] || [ "$hs" -eq 0 ] 2>/dev/null; then
		hs=$(wg show "$IF" latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	fi
	if [ -n "$hs" ] && [ "$hs" -gt 0 ]; then age=$((now - hs)); else age=-1; fi
	echo "hs_age=$age"
	if [ "$age" -ge 0 ] && [ "$age" -lt 180 ]; then echo "handshake=1"; else echo "handshake=0"; fi
	;;

xray-hwid)
	ensure_xray_hwid() {
		umask 077
		mkdir -p /etc/xray 2>/dev/null || { echo "cannot create /etc/xray" >&2; return 1; }
		chmod 700 /etc/xray 2>/dev/null || true
		if [ ! -s /etc/xray/hwid ]; then
			_xh_new=""
			if command -v hexdump >/dev/null 2>&1; then
				_xh_new=$(head -c 16 /dev/urandom | hexdump -v -e '16/1 "%02x"' 2>/dev/null)
			fi
			if [ -z "$_xh_new" ] && command -v od >/dev/null 2>&1; then
				_xh_new=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n' 2>/dev/null)
			fi
			[ -n "$_xh_new" ] || { echo "failed to generate hwid" >&2; return 1; }
			printf '%s\n' "$_xh_new" > /etc/xray/hwid.$$ && chmod 600 /etc/xray/hwid.$$ && mv -f /etc/xray/hwid.$$ /etc/xray/hwid || { rm -f /etc/xray/hwid.$$; return 1; }
		fi
		chmod 600 /etc/xray/hwid 2>/dev/null || true
		_xh_val=$(tr -d ' \t\r\n' < /etc/xray/hwid 2>/dev/null)
		[ -n "$_xh_val" ] || { echo "empty hwid" >&2; return 1; }
		printf '%s\n' "$_xh_val"
	}
	_xh_raw=$(ensure_xray_hwid) || exit 1
	_xh_len=${#_xh_raw}
	if [ "$_xh_len" -gt 8 ]; then
		_xh_head=$(printf '%s' "$_xh_raw" | cut -c1-4)
		_xh_tail=$(printf '%s' "$_xh_raw" | awk '{print substr($0, length($0)-3)}')
		echo "hwid_masked=${_xh_head}****${_xh_tail}"
	else
		echo "hwid_masked=****"
	fi
	echo "hwid_present=1"
	;;

xray-ua-get)
	if [ -s /etc/xray/sub.ua ]; then
		_xug=$(head -n 1 /etc/xray/sub.ua | tr -d '\r\n')
		if valid_xray_ua "$_xug"; then
			printf 'ua=%s\n' "$_xug"
		fi
	fi
	echo "ok"
	;;

xray-ua-set)
	_xus=$(head -n 1 | tr -d '\r\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	if [ -z "$_xus" ]; then
		rm -f /etc/xray/sub.ua 2>/dev/null || true
		echo "ok"
		exit 0
	fi
	valid_xray_ua "$_xus" || { echo "invalid user agent" >&2; exit 1; }
	umask 077
	mkdir -p /etc/xray 2>/dev/null || { echo "cannot create /etc/xray" >&2; exit 1; }
	chmod 700 /etc/xray 2>/dev/null || true
	printf '%s\n' "$_xus" > /etc/xray/sub.ua.$$ && chmod 600 /etc/xray/sub.ua.$$ && mv -f /etc/xray/sub.ua.$$ /etc/xray/sub.ua || { rm -f /etc/xray/sub.ua.$$; echo "failed to save user agent" >&2; exit 1; }
	echo "ok"
	;;

xray-fetch)
	# argv: optional validated User-Agent (defaults to /etc/xray/sub.ua if saved, else RouterPilot/<version>).
	# stdin: subscription URL (never passed in argv, never persisted on router).
	_xf_ua="${1:-}"
	if [ -z "$_xf_ua" ] && [ -s /etc/xray/sub.ua ]; then
		_xf_ua=$(head -n 1 /etc/xray/sub.ua | tr -d '\r\n')
	fi
	valid_xray_ua "$_xf_ua" || { echo "invalid user agent" >&2; exit 1; }
	case "$_xf_ua" in
		RouterPilot/*)
			case "$_xf_ua" in
				*"("*) _xf_send_ua="$_xf_ua" ;;
				*) _xf_send_ua="${_xf_ua} (OpenWrt; Linux)" ;;
			esac
			;;
		*)
			_xf_send_ua="$_xf_ua"
			;;
	esac
	_xf_url=$(head -n 1 | tr -d '\r\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	case "$_xf_url" in
		http://*|https://*) ;;
		*) echo "invalid subscription URL" >&2; exit 1 ;;
	esac
	case "$_xf_url" in
		*[[:space:]]*) echo "invalid subscription URL" >&2; exit 1 ;;
	esac
	umask 077
	mkdir -p /etc/xray 2>/dev/null || { echo "cannot create /etc/xray" >&2; exit 1; }
	chmod 700 /etc/xray 2>/dev/null || true
	if [ ! -s /etc/xray/hwid ]; then
		_xf_new=""
		if command -v hexdump >/dev/null 2>&1; then
			_xf_new=$(head -c 16 /dev/urandom | hexdump -v -e '16/1 "%02x"' 2>/dev/null)
		fi
		if [ -z "$_xf_new" ] && command -v od >/dev/null 2>&1; then
			_xf_new=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n' 2>/dev/null)
		fi
		[ -n "$_xf_new" ] || { echo "failed to generate hwid" >&2; exit 1; }
		printf '%s\n' "$_xf_new" > /etc/xray/hwid.$$ && chmod 600 /etc/xray/hwid.$$ && mv -f /etc/xray/hwid.$$ /etc/xray/hwid || { rm -f /etc/xray/hwid.$$; exit 1; }
	fi
	chmod 600 /etc/xray/hwid 2>/dev/null || true
	_xf_hwid=$(tr -d ' \t\r\n' < /etc/xray/hwid 2>/dev/null)
	[ -n "$_xf_hwid" ] || { echo "empty hwid" >&2; exit 1; }
	command -v curl >/dev/null 2>&1 || { echo "curl is required on the router to fetch Xray subscriptions with x-hwid" >&2; exit 1; }
	_xf_os_ver=$(sed -n 's/^VERSION_ID=//p' /etc/os-release 2>/dev/null | head -n 1 | tr -d "\"'\r\n")
	[ -n "$_xf_os_ver" ] || _xf_os_ver="OpenWrt"
	_xf_model=$(tr -d '\r\n\t' < /tmp/sysinfo/model 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	[ -n "$_xf_model" ] || _xf_model="OpenWrt Router"
	_xf_hdr="/tmp/pilot-xfetch.hdr.$$"
	_xf_body="/tmp/pilot-xfetch.body.$$"
	: > "$_xf_hdr"; chmod 600 "$_xf_hdr"
	: > "$_xf_body"; chmod 600 "$_xf_body"
	_xf_code=$(curl -sS -m 30 -L -A "$_xf_send_ua" -H "x-hwid: $_xf_hwid" -H "x-device-os: OpenWrt" -H "x-ver-os: $_xf_os_ver" -H "x-device-model: $_xf_model" -D "$_xf_hdr" -o "$_xf_body" -w '%{http_code}' "$_xf_url")
	_xf_rc=$?
	if [ "$_xf_rc" != 0 ] && { [ -z "$_xf_code" ] || [ "$_xf_code" = "000" ]; }; then
		rm -f "$_xf_hdr" "$_xf_body"
		echo "subscription download failed" >&2
		exit 1
	fi
	_xf_title=$(awk -F':' 'tolower($1)=="profile-title"{sub(/^[^:]*:[[:space:]]*/,""); sub(/\r$/,""); print; exit}' "$_xf_hdr" 2>/dev/null)
	_xf_int=$(awk -F':' 'tolower($1)=="profile-update-interval"{sub(/^[^:]*:[[:space:]]*/,""); sub(/\r$/,""); print; exit}' "$_xf_hdr" 2>/dev/null)
	echo "http_status=${_xf_code:-200}"
	echo "header_profile_title=$_xf_title"
	echo "header_profile_update_interval=$_xf_int"
	echo "---BODY---"
	cat "$_xf_body"
	rm -f "$_xf_hdr" "$_xf_body"
	;;

xray-check)
	# xray-check [iface] [expected_dev]
	_xck_if="${1:-xray}"
	_xck_dev="${2:-}"
	valid_ifname "$_xck_if" || { echo "bad interface" >&2; exit 1; }
	xray_check_uci "$_xck_if" "$_xck_dev"
	echo "exists=$_xc_exists"
	echo "drift=$_xc_drift"
	[ -n "$_xc_overlap" ] && echo "overlap=$_xc_overlap"
	echo "ok"
	;;

xray-setup)
	# xray-setup [iface] [dev] [ipaddr] — creates or repairs Xray UCI without profile.
	_xs_if="${1:-xray}"
	_xs_dev="${2:-xray0}"
	_xs_ip="${3:-172.19.0.1}"
	valid_ifname "$_xs_if" || { echo "bad interface" >&2; exit 1; }
	valid_ifname "$_xs_dev" || { echo "bad tun device name" >&2; exit 1; }
	xray_apply_uci "$_xs_if" "$_xs_dev" "$_xs_ip"
	ensure_vpn_scripts || { echo "could not install vpn scripts" >&2; exit 1; }
	echo "ok"
	echo "mode=setup"
	echo "iface=$_xs_if"
	echo "device=$_xs_dev"
	if [ "$_xs_ip" = "none" ]; then
		echo "proto=none"
	else
		echo "proto=static"
		echo "ipaddr=${_xs_ip%/30}"
	fi
	;;

xray-apply)
	# xray-apply [iface] [repair] [ipaddr]; stdin: router-ready Xray JSON config.
	_xa_if="${1:-xray}"
	_xa_mode="${2:-}"
	_xa_ip="${3:-172.19.0.1}"
	valid_ifname "$_xa_if" || { echo "bad interface" >&2; exit 1; }
	_xa_tun_dev="${PILOT_TUN_DEV:-/dev/net/tun}"
	[ -e "$_xa_tun_dev" ] || { echo "tun device missing ($_xa_tun_dev); install kmod-tun" >&2; exit 1; }
	command -v xray >/dev/null 2>&1 || [ -x /usr/bin/xray ] || { echo "xray-core is not installed" >&2; exit 1; }
	umask 077
	_xa_tmp="/tmp/xray-new.$$.json"
	cat > "$_xa_tmp"
	chmod 600 "$_xa_tmp"
	[ -s "$_xa_tmp" ] || { rm -f "$_xa_tmp"; echo "empty xray config" >&2; exit 1; }
	if ! _xa_test_out=$(xray run -test -format json -config "$_xa_tmp" 2>&1); then
		rm -f "$_xa_tmp"
		_xa_err_line=$(printf '%s\n' "$_xa_test_out" | grep -iE 'error|failed|invalid|unknown|require|missing' | tail -n 1 | tr -d '\r')
		[ -n "$_xa_err_line" ] || _xa_err_line=$(printf '%s\n' "$_xa_test_out" | tail -n 1 | tr -d '\r')
		if [ -n "$_xa_err_line" ]; then
			echo "xray config test failed: $_xa_err_line" >&2
		else
			echo "xray config test failed" >&2
		fi
		exit 1
	fi
	_xa_dev=$(tr -d ' \t\r\n' < "$_xa_tmp" | grep -o '"name":"[A-Za-z0-9_.-]*"' | head -n 1 | sed 's/^"name":"//; s/"$//')
	[ -n "$_xa_dev" ] || _xa_dev="xray0"
	valid_ifname "$_xa_dev" || { rm -f "$_xa_tmp"; echo "bad tun device name" >&2; exit 1; }

	xray_check_uci "$_xa_if" "$_xa_dev"
	if [ "$_xc_exists" = 1 ] && [ -n "$_xc_drift" ] && [ "$_xa_mode" != "repair" ]; then
		if [ "$_xc_proto" = "none" ] && [ ! -f /etc/xray/config.json ]; then
			:
		else
			rm -f "$_xa_tmp"
			echo "xray_drift=1"
			echo "drift=$_xc_drift"
			[ -n "$_xc_overlap" ] && echo "overlap=$_xc_overlap"
			echo "xray interface drift: $_xc_drift" >&2
			exit 2
		fi
	fi

	mkdir -p /etc/xray 2>/dev/null || { rm -f "$_xa_tmp"; echo "cannot create /etc/xray" >&2; exit 1; }
	chmod 700 /etc/xray 2>/dev/null || true
	mv -f "$_xa_tmp" /etc/xray/config.json || { rm -f "$_xa_tmp"; echo "failed to save /etc/xray/config.json" >&2; exit 1; }
	chmod 600 /etc/xray/config.json

	uci -q delete xray.config.confdir 2>/dev/null || true
	uci -q set xray.enabled.enabled='1'
	uci commit xray >/dev/null 2>&1 || true
	/etc/init.d/xray enable >/dev/null 2>&1 || true

	if [ "$_xc_exists" = 1 ] && [ -z "$_xc_drift" ] && [ "$_xa_mode" != "repair" ]; then
		/etc/init.d/xray reload >/dev/null 2>&1 || /etc/init.d/xray restart >/dev/null 2>&1 || { echo "xray reload failed" >&2; exit 1; }
		echo "ok"
		echo "mode=reload"
		echo "iface=$_xa_if"
		echo "device=$_xa_dev"
		exit 0
	fi

	xray_apply_uci "$_xa_if" "$_xa_dev" "$_xa_ip"
	/etc/init.d/xray restart >/dev/null 2>&1 || /etc/init.d/xray start >/dev/null 2>&1 || { echo "xray start failed" >&2; exit 1; }
	ensure_vpn_scripts || { echo "could not install vpn scripts" >&2; exit 1; }
	echo "ok"
	if [ "$_xa_mode" = "repair" ]; then
		echo "mode=repair"
	else
		echo "mode=create"
	fi
	echo "iface=$_xa_if"
	echo "device=$_xa_dev"
	;;

xray-stop)
	/etc/init.d/xray stop >/dev/null 2>&1 || true
	/etc/init.d/xray disable >/dev/null 2>&1 || true
	rm -f /etc/xray/config.json 2>/dev/null || true
	echo "ok"
	;;

usage)
	# Persistent traffic accounting from vnstat (wan, awg0, awg1).
	# Two JSON documents separated by a line "---".
	command -v vnstat >/dev/null 2>&1 || { echo "vnstat is not installed" >&2; exit 1; }
	vnstat --json d 31 2>/dev/null
	echo "---"
	vnstat --json m 12 2>/dev/null
	;;

journal)
	tail -n 300 /overlay/persistlog/failover.log 2>/dev/null
	;;

# ---- settings -------------------------------------------------------------

settings)
	migrate_legacy_force
	_mf=$(get_migrated_from)
	[ -n "$_mf" ] && echo "migrated_from=$_mf"
	f=$(read_ifname_file /etc/vpnsplit/force)
	_mode=""
	case "$f" in
		wan|direct) _mode="$f" ;;
		*)
			if [ -n "$f" ] && valid_ifname "$f"; then
				for _t in $(list_vpns); do
					if [ "$_t" = "$f" ]; then
						_mode="$f"
						break
					fi
				done
			fi
			;;
	esac
	if [ -n "$_mode" ]; then
		echo "mode=$_mode"
	else
		[ -f $FULL_NFT ] && echo "mode=full" || echo "mode=auto"
	fi
	echo "hostname=$(uci -q get system.@system[0].hostname)"
	echo "zonename=$(uci -q get system.@system[0].zonename)"
	echo "timezone=$(uci -q get system.@system[0].timezone)"
	echo "router_time=$(date '+%H:%M %d.%m.%Y')"
	echo "lan_ip=$(uci -q get network.lan.ipaddr)"
	echo "dhcp_start=$(uci -q get dhcp.lan.start)"
	echo "dhcp_limit=$(uci -q get dhcp.lan.limit)"
	echo "dhcp_lease=$(uci -q get dhcp.lan.leasetime)"
	if [ -n "$(awk -F: '$1=="root"{print $2}' /etc/shadow)" ]; then echo "password=1"; else echo "password=0"; fi
	echo "ssh_port=$(uci -q get dropbear.@dropbear[0].Port)"
	echo "ssh_wan=$(uci -q get dropbear.@dropbear[0].Interface | grep -c wan)"
	echo "caps_key=$(caps_key)"
	for r in 0 1; do
		[ -n "$(uci -q get wireless.radio$r)" ] || continue
		dis=$(uci -q get wireless.radio$r.disabled)
		[ "$dis" = 1 ] && on=0 || on=1
		echo "wifi${r}_on=$on"
		echo "wifi${r}_band=$(uci -q get wireless.radio$r.band)"
		echo "wifi${r}_channel=$(uci -q get wireless.radio$r.channel)"
		echo "wifi${r}_ssid=$(uci -q get wireless.default_radio$r.ssid)"
		echo "wifi${r}_key=$(uci -q get wireless.default_radio$r.key)"
		echo "wifi${r}_enc=$(uci -q get wireless.default_radio$r.encryption)"
		echo "wifi${r}_clients=$(iw dev phy$r-ap0 station dump 2>/dev/null | grep -c '^Station')"
		echo "wifi${r}_htmode=$(uci -q get wireless.radio$r.htmode)"
		echo "wifi${r}_hidden=$(uci -q get wireless.default_radio$r.hidden)"
		echo "wifi${r}_txpower=$(uci -q get wireless.radio$r.txpower)"
		echo "wifi${r}_country=$(uci -q get wireless.radio$r.country)"
		echo "wifi${r}_wmm=$(wifi_flag_or wireless.default_radio$r.wmm 1)"
		echo "wifi${r}_isolate=$(wifi_flag_or wireless.default_radio$r.isolate 0)"
		_mf=$(uci -q get wireless.default_radio$r.macfilter)
		[ -n "$_mf" ] || _mf=disable
		echo "wifi${r}_macfilter=$_mf"
		echo "wifi${r}_maclist=$(uci -q get wireless.default_radio$r.maclist)"
		echo "wifi${r}_ieee80211r=$(wifi_flag_or wireless.default_radio$r.ieee80211r 0)"
		echo "wifi${r}_ieee80211k=$(wifi_flag_or wireless.default_radio$r.ieee80211k 0)"
		echo "wifi${r}_bss_transition=$(wifi_flag_or wireless.default_radio$r.bss_transition 0)"
		echo "wifi${r}_mobility_domain=$(uci -q get wireless.default_radio$r.mobility_domain)"
		echo "wifi${r}_ft_over_ds=$(wifi_flag_or wireless.default_radio$r.ft_over_ds 0)"
		echo "wifi${r}_ft_psk_generate_local=$(wifi_flag_or wireless.default_radio$r.ft_psk_generate_local 1)"
		echo "wifi${r}_ieee80211w=$(uci -q get wireless.default_radio$r.ieee80211w)"
		echo "wifi${r}_disassoc_low_ack=$(wifi_flag_or wireless.default_radio$r.disassoc_low_ack 1)"
		echo "wifi${r}_mcast_to_ucast=$(wifi_flag_or wireless.default_radio$r.multicast_to_unicast 0)"
		echo "wifi${r}_noscan=$(wifi_flag_or wireless.radio$r.noscan 0)"
		wifi_live_status "$r"
	done
	echo "upnp=$(uci -q get upnpd.config.enabled)"
	[ -f /etc/vpnsplit/leds-off ] && echo "leds=0" || echo "leds=1"
	is_zapret_installed && echo "zapret_installed=1" || echo "zapret_installed=0"
	echo "reboot_cron=$(grep '# pilot-reboot' /etc/crontabs/root 2>/dev/null | head -1 | awk '{print $1, $2, $5}')"
	df -k /overlay 2>/dev/null | awk 'NR==2{print "overlay_kb=" $2 " " $3}'
	;;

caps)
	# What the router is and can do. Changes only with firmware, packages or
	# the radio setup (see caps_key), so the app keeps it between launches.
	echo "caps_key=$(caps_key)"
	echo "model=$(cat /tmp/sysinfo/model 2>/dev/null)"
	echo "firmware=$(sed -n "s/^DISTRIB_DESCRIPTION='\(.*\)'/\1/p" /etc/openwrt_release)"
	echo "kernel=$(uname -r)"
	awk '/MemTotal/{print "mem_total_kb=" $2}' /proc/meminfo
	is_zapret_installed && echo "zapret_installed=1" || echo "zapret_installed=0"
	[ -x /etc/init.d/miniupnpd ] && echo "upnp_installed=1" || echo "upnp_installed=0"
	[ -x /etc/init.d/adblock-fast ] && echo "adblock_installed=1" || echo "adblock_installed=0"
	command -v vnstat >/dev/null 2>&1 && echo "vnstat_installed=1" || echo "vnstat_installed=0"
	echo "rule_sources_supported=1"
	dnsmasq_supports_nftset && echo "dnsmasq_nftset=1" || echo "dnsmasq_nftset=0"
	for r in 0 1; do
		[ -n "$(uci -q get wireless.radio$r)" ] || continue
		p=$(iwinfo nl80211 phyname radio$r 2>/dev/null)
		[ -n "$p" ] || continue
		echo "wifi${r}_htmodes=$(iwinfo $p-ap0 htmodelist 2>/dev/null)"
		_freq=$(iwinfo $p-ap0 freqlist 2>/dev/null)
		echo "wifi${r}_channels=$(printf '%s\n' "$_freq" | grep -viE 'radar|RADAR' | sed -n 's/.*Channel[[:space:]]*\([0-9][0-9]*\).*/\1/p' | tr '\n' ' ')"
		echo "wifi${r}_dfs_channels=$(printf '%s\n' "$_freq" | grep -iE 'radar|RADAR' | sed -n 's/.*Channel[[:space:]]*\([0-9][0-9]*\).*/\1/p' | tr '\n' ' ')"
	done
	;;

wifi-air)
	# wifi-air [seconds]: what the air looks like on each radio. Read-only:
	# nothing here takes the radio off its channel. Neighbours come from the
	# driver's scan cache, which beacons heard on the working channel keep
	# fresh; other channels show up only after wifi-scan.
	#   radio=r|iface|band|freq|channel|width|center1|country|noise
	#   chan=r|channel|freq|max_dbm|flags|widths   flags: off,noir,dfs + DFS state
	#   load=r|freq|busy|rx|tx|window_ms           % of air time in the sample window
	#   survey=r|freq|inuse|noise|active_ms|busy_ms|rx_ms|tx_ms   since boot / last scan
	#   bss=r|bssid|freq|signal|primary|width|center|seen_ms|ssid
	#       center: channel number in the middle of a 40/80/160 MHz block
	s=${1:-2}
	case "$s" in [1-9]|10) ;; *) echo "seconds must be 1..10" >&2; exit 1 ;; esac
	SURVEY='function out() { if (f != "" && a != "") printf "%s|%s|%s|%s|%s|%s|%s|%s\n", r, f, u, n, a, b, rx, tx }
		/frequency:/ { out(); f=$2+0; u=($0 ~ /in use/) ? 1 : 0; n=""; a=""; b=""; rx=""; tx="" }
		/noise:/ { n=$2 }
		/channel active time:/ { a=$4 }
		/channel busy time:/ { b=$4 }
		/channel receive time:/ { rx=$4 }
		/channel transmit time:/ { tx=$4 }
		END { out() }'
	trap 'rm -f /tmp/pilot-air1.* /tmp/pilot-air2.*' EXIT
	radios=""
	for r in 0 1 2; do
		[ -n "$(uci -q get wireless.radio$r)" ] || continue
		p=$(iwinfo nl80211 phyname radio$r 2>/dev/null)
		[ -n "$p" ] && [ -d /sys/class/net/$p-ap0 ] || continue
		radios="$radios $r:$p"
		iw dev $p-ap0 survey dump 2>/dev/null | awk -v r=$r "$SURVEY" > /tmp/pilot-air1.$r
	done
	t0=$(cut -d' ' -f1 /proc/uptime)
	sleep $s
	t1=$(cut -d' ' -f1 /proc/uptime)
	reg=$(iw reg get 2>/dev/null)
	for rp in $radios; do
		r=${rp%%:*}; p=${rp#*:}; i=$p-ap0
		iw dev $i survey dump 2>/dev/null | awk -v r=$r "$SURVEY" > /tmp/pilot-air2.$r
		cc=$(echo "$reg" | awk -v want="phy#${p#phy}" '
			/^global/ { cur="global" } /^phy#/ { cur=$1 }
			/^country/ { c[cur]=substr($2, 1, 2) }
			END { print (want in c) ? c[want] : c["global"] }')
		noise=$(awk -F'|' '$3==1 {print $4; exit}' /tmp/pilot-air2.$r)
		iw dev $i info 2>/dev/null | awk -v r=$r -v i=$i -v b="$(uci -q get wireless.radio$r.band)" -v cc="$cc" -v n="$noise" '
			/^\tchannel/ { f=$3; gsub(/\(/, "", f); printf "radio=%s|%s|%s|%s|%s|%s|%s|%s|%s\n", r, i, b, f, $2, $6, $9, cc, n }'
		iw phy $p channels 2>/dev/null | awk -v r=$r '
			function out() { if (c != "") { sub(/^,/, "", fl); printf "chan=%s|%s|%s|%s|%s|%s\n", r, c, f, pw, fl, w } }
			/\* [0-9.]+ MHz \[[0-9]+\]/ { out(); f=int($2); c=$4; gsub(/[^0-9]/, "", c); pw=""; fl=""; w=""; if ($0 ~ /disabled/) fl=",off" }
			/No IR/ { fl=fl ",noir" }
			/Radar detection/ { fl=fl ",dfs" }
			/Maximum TX power:/ { pw=$4 }
			/Channel widths:/ { w=$0; sub(/.*Channel widths: */, "", w); sub(/ +$/, "", w) }
			/DFS state:/ { fl=fl "," $3 }
			END { out() }'
		awk -F'|' -v r=$r -v ms=$(awk -v a=$t0 -v b=$t1 'BEGIN { printf "%d", (b - a) * 1000 }') '
			FNR==NR { if ($3==1) { f=$2; a=$5; b=$6; x=$7; t=$8 } next }
			$3==1 && $2==f && $5 > a {
				d=$5 - a
				printf "load=%s|%s|%d|%d|%d|%s\n", r, f, 100 * ($6 - b) / d, 100 * ($7 - x) / d, 100 * ($8 - t) / d, ms
			}' /tmp/pilot-air1.$r /tmp/pilot-air2.$r
		sed 's/^/survey=/' /tmp/pilot-air2.$r
		rm -f /tmp/pilot-air1.$r /tmp/pilot-air2.$r
		iw dev $i scan dump 2>/dev/null | awk -v r=$r '
			function out() { if (m != "") { gsub(/\|/, "/", ss); printf "bss=%s|%s|%s|%s|%s|%s|%s|%s|%s\n", r, m, f, sg, pc, w, c1, ls, ss } }
			/^BSS / { out(); m=substr($2, 1, 17); f=""; sg=""; pc=""; w=20; c1=""; ls=""; ss=""; next }
			/^\tfreq:/ { f=int($2) }
			/^\tsignal:/ { sg=int($2) }
			/^\tlast seen:/ { ls=$3 }
			/^\tSSID:/ { ss=substr($0, index($0, "SSID:") + 6) }
			/\* primary channel:/ { pc=$4 }
			/\* secondary channel offset: above/ { w=40; c1=pc + 2 }
			/\* secondary channel offset: below/ { w=40; c1=pc - 2 }
			/\* channel width: [1-3] / { w=($4 == 1) ? 80 : 160 }
			/\* center freq segment 1:/ { c1=$6 }
			/\* center freq segment 2:/ { if ($6 > 0 && w == 80) { w=160; c1=$6 } }
			END { out() }'
	done
	;;

wifi-scan)
	# wifi-scan <radio>: a real scan of every channel, after which wifi-air
	# lists neighbours and air time everywhere. The radio leaves its channel
	# for a few dozen ms per channel, so Wi-Fi clients may stall for a moment;
	# the app runs this only when the user asks.
	r=$1
	case "$r" in 0|1|2) ;; *) echo "radio must be 0, 1 or 2" >&2; exit 1 ;; esac
	p=$(iwinfo nl80211 phyname radio$r 2>/dev/null)
	[ -n "$p" ] && [ -d /sys/class/net/$p-ap0 ] || { echo "radio$r is off" >&2; exit 1; }
	iw dev $p-ap0 scan ap-force >/dev/null 2>&1 || { echo "scan failed" >&2; exit 1; }
	echo ok
	;;

leases)
	# Reserved addresses: name|mac|ip
	i=0
	while uci -q get dhcp.@host[$i] >/dev/null 2>&1; do
		echo "$(uci -q get dhcp.@host[$i].name)|$(uci -q get dhcp.@host[$i].mac)|$(uci -q get dhcp.@host[$i].ip)"
		i=$((i + 1))
	done
	;;

delete-lease)
	mac=$(echo "$1" | tr 'A-F' 'a-f')
	case "$mac" in *[!0-9a-f:]*|"") echo "bad mac" >&2; exit 1 ;; esac
	i=0; found=""
	while uci -q get dhcp.@host[$i] >/dev/null 2>&1; do
		if [ "$(uci -q get dhcp.@host[$i].mac | tr 'A-F' 'a-f')" = "$mac" ]; then found=$i; break; fi
		i=$((i + 1))
	done
	[ -n "$found" ] || { echo "no reservation for this device" >&2; exit 1; }
	uci delete dhcp.@host[$found]
	uci commit dhcp
	/etc/init.d/dnsmasq reload >/dev/null 2>&1
	echo ok
	;;

set-dhcp)
	# set-dhcp <start> <limit> <leasetime>
	s=$1; l=$2; t=$3
	case "$s$l" in *[!0-9]*|"") echo "start and limit must be numbers" >&2; exit 1 ;; esac
	[ "$s" -ge 2 ] && [ "$s" -le 254 ] || { echo "start must be 2..254" >&2; exit 1; }
	[ "$l" -ge 1 ] && [ $((s + l - 1)) -le 254 ] || { echo "pool goes past .254" >&2; exit 1; }
	echo "$t" | grep -qE '^([0-9]+[mhd]|infinite)$' || { echo "bad lease time" >&2; exit 1; }
	save_backup_uci dhcp
	uci set dhcp.lan.start="$s"
	uci set dhcp.lan.limit="$l"
	uci set dhcp.lan.leasetime="$t"
	uci commit dhcp
	/etc/init.d/dnsmasq reload >/dev/null 2>&1
	echo ok
	;;

set-upnp)
	[ -x /etc/init.d/miniupnpd ] || { echo "UPnP (miniupnpd) is not installed" >&2; exit 1; }
	case "$1" in
		on) uci set upnpd.config.enabled=1; uci commit upnpd; /etc/init.d/miniupnpd enable; /etc/init.d/miniupnpd restart >/dev/null 2>&1 ;;
		off) uci set upnpd.config.enabled=0; uci commit upnpd; /etc/init.d/miniupnpd stop >/dev/null 2>&1; /etc/init.d/miniupnpd disable ;;
		*) echo "on or off" >&2; exit 1 ;;
	esac
	echo ok
	;;

set-leds)
	# Night mode: every LED dark, survives a reboot through /etc/init.d/pilot-leds.
	case "$1" in
	off)
		touch /etc/vpnsplit/leds-off
		cat > /etc/init.d/pilot-leds << 'EOS'
#!/bin/sh /etc/rc.common
# RouterPilot: keep all LEDs dark while /etc/vpnsplit/leds-off exists.
START=99
start() {
	[ -f /etc/vpnsplit/leds-off ] || return 0
	/etc/init.d/led-internet stop >/dev/null 2>&1
	for l in /sys/class/leds/*; do echo none > "$l/trigger" 2>/dev/null; echo 0 > "$l/brightness" 2>/dev/null; done
}
EOS
		chmod 755 /etc/init.d/pilot-leds
		/etc/init.d/pilot-leds enable
		[ -x /etc/init.d/led-internet ] && { /etc/init.d/led-internet stop >/dev/null 2>&1; /etc/init.d/led-internet disable; }
		/etc/init.d/pilot-leds start
		;;
	on)
		rm -f /etc/vpnsplit/leds-off
		[ -x /etc/init.d/pilot-leds ] && /etc/init.d/pilot-leds disable
		/etc/init.d/led start >/dev/null 2>&1
		[ -x /etc/init.d/led-internet ] && { /etc/init.d/led-internet enable; /etc/init.d/led-internet start >/dev/null 2>&1; }
		;;
	*) echo "on or off" >&2; exit 1 ;;
	esac
	sync_sysupgrade_conf || true
	echo ok
	;;

set-reboot-schedule)
	# set-reboot-schedule off | <minute> <hour> <weekday|*>
	C=/etc/crontabs/root
	m=$1; h=$2; d=$3
	if [ "$m" != off ]; then
		case "$m$h" in *[!0-9]*|"") echo "bad time" >&2; exit 1 ;; esac
		[ "$m" -le 59 ] && [ "$h" -le 23 ] || { echo "bad time" >&2; exit 1; }
		case "$d" in "*"|[0-6]) ;; *) echo "bad weekday" >&2; exit 1 ;; esac
	fi
	touch $C
	sed -i '/# pilot-reboot/d' $C
	# The sleep keeps a router whose clock is not synced yet from rebooting twice.
	[ "$m" != off ] && echo "$m $h * * $d sleep 70 && touch /etc/banner && reboot # pilot-reboot" >> $C
	/etc/init.d/cron restart >/dev/null 2>&1
	echo ok
	;;

adblock)
	[ -x /etc/init.d/adblock-fast ] || { echo "installed=0"; exit 0; }
	echo "installed=1"
	echo "enabled=$(uci -q get adblock-fast.config.enabled)"
	echo "entries=$(/etc/init.d/adblock-fast status 2>&1 | grep -oE 'blocking [0-9]+' | grep -oE '[0-9]+')"
	i=0
	while uci -q get adblock-fast.@file_url[$i] >/dev/null 2>&1; do
		echo "list=$i|$(uci -q get adblock-fast.@file_url[$i].enabled)|$(uci -q get adblock-fast.@file_url[$i].name)"
		i=$((i + 1))
	done
	;;

set-adblock)
	# set-adblock on|off; stdin (optional): indices of block lists to enable, one per line.
	[ -x /etc/init.d/adblock-fast ] || { echo "adblock-fast is not installed" >&2; exit 1; }
	want=" $(cat | tr -cs '0-9' ' ') "
	if [ -n "$(echo $want)" ]; then
		i=0
		while uci -q get adblock-fast.@file_url[$i] >/dev/null 2>&1; do
			case "$want" in *" $i "*) v=1 ;; *) v=0 ;; esac
			uci set adblock-fast.@file_url[$i].enabled=$v
			i=$((i + 1))
		done
	fi
	case "$1" in
		on) uci set adblock-fast.config.enabled=1; uci commit adblock-fast; /etc/init.d/adblock-fast enable; /etc/init.d/adblock-fast restart >/dev/null 2>&1 ;;
		off) uci set adblock-fast.config.enabled=0; uci commit adblock-fast; /etc/init.d/adblock-fast stop >/dev/null 2>&1; /etc/init.d/adblock-fast disable ;;
		*) echo "on or off" >&2; exit 1 ;;
	esac
	echo "entries=$(/etc/init.d/adblock-fast status 2>&1 | grep -oE 'blocking [0-9]+' | grep -oE '[0-9]+')"
	;;

diag)
	# diag ping|trace|lookup|path <host> [interface]
	kind=$1; host=$2; via=$3
	case "$host" in *[!A-Za-z0-9.:-]*|""|-*) echo "bad host" >&2; exit 1 ;; esac
	if [ -n "$via" ] && ! valid_ifname "$via"; then
		skip_bad_ifname "$via"
		echo "bad interface" >&2
		exit 1
	fi
	case "$kind" in
	ping)
		if [ -n "$via" ]; then ping -c 4 -W 2 -I "$via" "$host" 2>&1; else ping -c 4 -W 2 "$host" 2>&1; fi
		;;
	trace)
		if [ -n "$via" ]; then traceroute -n -w 2 -q 1 -m 20 -i "$via" "$host" 2>&1; else traceroute -n -w 2 -q 1 -m 20 "$host" 2>&1; fi
		;;
	lookup)
		nslookup "$host" 127.0.0.1 2>&1
		;;
	path)
		# Resolve through dnsmasq (this also fills the nft sets), then check
		# which marking set each address falls into.
		ns_out=$(nslookup "$host" 127.0.0.1 2>&1)
		ips=$(printf '%s\n' "$ns_out" | awk '/^Name:/{n=1} n && /^Address: [0-9.]+$/{print $2}' | head -4)
		ip6s=$(printf '%s\n' "$ns_out" | awk '/^Name:/{n=1} n && /^Address( [0-9]+)?: .*:/{print $2}' | head -4)
		echo "active=$(read_ifname_file /tmp/vpnsplit.active)"
		nft list chain inet fw4 pilot_fullvpn >/dev/null 2>&1 && echo "full=1"
		if [ -z "$ips" ]; then
			echo "noresolve=1"
			if [ -n "$ip6s" ]; then
				echo "noresolve_reason=ipv6_only"
			elif printf '%s\n' "$ns_out" | grep -qiE 'NXDOMAIN|Non-existent domain'; then
				echo "noresolve_reason=nxdomain"
			else
				echo "noresolve_reason=dns_error"
			fi
			exit 0
		fi
		_path_sets=$(prefix_mark_sets 2>/dev/null)
		for ip in $ips; do
			if nft get element inet fw4 vpn4 "{ $ip }" >/dev/null 2>&1; then v=vpn-list
			elif nft get element inet fw4 direct4 "{ $ip }" >/dev/null 2>&1; then v=direct-list
			else
				v=vpn
				for _set in $_path_sets; do
					case "$_set" in direct4|vpn4) continue ;; esac
					if nft get element inet fw4 "$_set" "{ $ip }" >/dev/null 2>&1; then
						v=prefix
						break
					fi
				done
			fi
			echo "ip=$ip|$v"
		done
		;;
	*) echo "unknown diagnostic" >&2; exit 1 ;;
	esac
	exit 0
	;;

backup)
	# Full settings archive (sysupgrade -b), base64 so it survives the text channel.
	old_umask=$(umask)
	umask 077
	f=$(mktemp /tmp/pilot-backup.XXXXXX.tar.gz 2>/dev/null || mktemp /tmp/pilot-backup.XXXXXX)
	if [ -z "$f" ]; then
		umask "$old_umask"
		echo "failed to create temporary file" >&2
		exit 1
	fi
	trap 'rm -f "$f"' EXIT INT TERM
	if ! sysupgrade -b "$f" >/dev/null 2>&1; then
		rm -f "$f"
		umask "$old_umask"
		echo "sysupgrade -b failed" >&2
		exit 1
	fi
	base64 < "$f" 2>/dev/null || base64 "$f"
	rm -f "$f"
	trap - EXIT INT TERM
	umask "$old_umask"
	;;

update-zapret)
	# Safely download and update zapret2 to specified version (default v1.0.6)
	VER="${1:-v1.0.6}"
	case "$VER" in ""|*[!A-Za-z0-9._-]*|*..*) echo "invalid_version=1" >&2; exit 1 ;; esac
	ARCH="linux-arm64"
	TAR="/tmp/zapret2-${VER}-openwrt-embedded.$$.tar.gz"
	URL="https://github.com/bol-van/zapret2/releases/download/${VER}/zapret2-${VER}-openwrt-embedded.tar.gz"
	WORK="/tmp/zapret-update-$$"
	BACKUP="/tmp/zapret-backup-$$"
	trap 'rm -rf "$WORK" "$BACKUP" "$TAR"' EXIT INT TERM

	echo "downloading=$VER"
	if [ ! -f "$TAR" ] || [ $(wc -c < "$TAR" 2>/dev/null || echo 0) -lt 1000000 ]; then
		curl -sSL -o "$TAR" "$URL" || { echo "download_failed=1" >&2; exit 1; }
	fi

	mkdir -p "$WORK" || { echo "mkdir_failed=1" >&2; exit 1; }
	tar -xzf "$TAR" -C "$WORK" || { rm -rf "$WORK"; echo "extract_failed=1" >&2; exit 1; }

	SRC="$WORK/zapret2-${VER}"
	[ -d "$SRC" ] || SRC="$WORK/zapret2"
	if [ ! -d "$SRC" ] || [ ! -f "$SRC/binaries/$ARCH/nfqws2" ]; then
		rm -rf "$WORK"
		echo "binaries_missing=1" >&2
		exit 1
	fi

	chmod 755 "$SRC/binaries/$ARCH/"* 2>/dev/null || true
	test_ver=$("$SRC/binaries/$ARCH/nfqws2" --version 2>/dev/null | head -n1)
	if [ -z "$test_ver" ]; then
		rm -rf "$WORK"
		echo "test_execution_failed=1" >&2
		exit 1
	fi

	was_running=0
	pgrep -f '/opt/zapret2/nfq2/nfqws2' >/dev/null 2>&1 && was_running=1
	[ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1 || true

	BACKUP="/tmp/zapret-backup-$$"
	mkdir -p "$BACKUP/ipset" "$BACKUP/custom.d"
	[ -f /opt/zapret2/config ] && cp /opt/zapret2/config "$BACKUP/config"
	for f in /opt/zapret2/ipset/*.txt; do
		[ -f "$f" ] && cp "$f" "$BACKUP/ipset/"
	done
	if [ -d /opt/zapret2/init.d/openwrt/custom.d ]; then
		cp -r /opt/zapret2/init.d/openwrt/custom.d/* "$BACKUP/custom.d/" 2>/dev/null || true
	fi

	mkdir -p /opt/zapret2/binaries/$ARCH
	mkdir -p /opt/zapret2/nfq2 /opt/zapret2/ip2net /opt/zapret2/mdig
	mkdir -p /opt/zapret2/init.d/openwrt/custom.d

	for d in common files lua blockcheck2.d ipset init.d; do
		[ -d "$SRC/$d" ] && cp -r "$SRC/$d" /opt/zapret2/
	done
	for f in blockcheck2.sh config.default install_bin.sh install_easy.sh install_prereq.sh uninstall_easy.sh; do
		[ -f "$SRC/$f" ] && cp "$SRC/$f" /opt/zapret2/
	done

	cp -f "$SRC/binaries/$ARCH/nfqws2" /opt/zapret2/binaries/$ARCH/
	cp -f "$SRC/binaries/$ARCH/ip2net" /opt/zapret2/binaries/$ARCH/
	cp -f "$SRC/binaries/$ARCH/mdig" /opt/zapret2/binaries/$ARCH/
	[ -f "$SRC/binaries/readme.txt" ] && cp -f "$SRC/binaries/readme.txt" /opt/zapret2/binaries/

	[ -f "$BACKUP/config" ] && cp -f "$BACKUP/config" /opt/zapret2/config
	for f in "$BACKUP"/ipset/*.txt; do
		[ -f "$f" ] && cp -f "$f" /opt/zapret2/ipset/
	done
	if [ -d "$BACKUP/custom.d" ]; then
		cp -r "$BACKUP/custom.d/"* /opt/zapret2/init.d/openwrt/custom.d/ 2>/dev/null || true
	fi
	rm -rf "$BACKUP" "$WORK"

	ln -sf "../binaries/$ARCH/nfqws2" /opt/zapret2/nfq2/nfqws2
	ln -sf "../binaries/$ARCH/ip2net" /opt/zapret2/ip2net/ip2net
	ln -sf "../binaries/$ARCH/mdig" /opt/zapret2/mdig/mdig
	ln -sf /opt/zapret2/init.d/openwrt/zapret2 /etc/init.d/zapret2

	chmod 755 /opt/zapret2/binaries/$ARCH/* 2>/dev/null || true
	chmod 755 /opt/zapret2/init.d/openwrt/zapret2 2>/dev/null || true
	chmod 755 /opt/zapret2/common/*.sh /opt/zapret2/ipset/*.sh /opt/zapret2/*.sh 2>/dev/null || true

	ensure_zapret_lastresort

	active_state=$(read_ifname_file /tmp/vpnsplit.active)
	forced_state=$(read_ifname_file /etc/vpnsplit/force)
	if [ "$was_running" = 1 ] || [ "$active_state" = "wan" ] || [ "$forced_state" = "wan" ]; then
		/etc/init.d/zapret2 start >/dev/null 2>&1 || /etc/init.d/zapret2 restart >/dev/null 2>&1 || true
	fi

	res_ver=$(/opt/zapret2/nfq2/nfqws2 --version 2>/dev/null | head -n1)
	echo "updated=1"
	echo "version=$res_ver"
	echo "running=$(pgrep -f '/opt/zapret2/nfq2/nfqws2' >/dev/null 2>&1 && echo 1 || echo 0)"
	;;

set-mode)
	# Routing policy:
	# auto  split vpn: VPN plus the saved direct list; clears force pin
	# full  split vpn off (RU and the saved list via VPN); list files stay; clears force pin
	# <vpn> | wan | direct  path pinned by hand; auto routing will not switch while pinned
	# (A manual awg1 is no longer offered; an old /etc/vpnsplit/force=awg1
	# is still honoured until another mode is picked.)
	m=$1
	case "$m" in
		auto|full|wan|direct) ;;
		*)
			if ! valid_ifname "$m"; then
				echo "mode must be auto, full, a vpn, wan or direct" >&2
				exit 1
			fi
			_known=0
			for _t in $(list_vpns); do
				[ "$_t" = "$m" ] && _known=1
			done
			if [ "$_known" != 1 ]; then
				echo "vpn $m not found" >&2
				exit 1
			fi
			;;
	esac
	if [ "$m" = full ]; then
		_full_tuns=$(list_vpns)
		if [ -z "$_full_tuns" ]; then
			echo "Режим «Всё через VPN» не применён: VPN нет." >&2
			exit 1
		fi
	fi
	[ -f /etc/vpnsplit/force ] && _sm_had_force=1 || _sm_had_force=0
	before=$(read_ifname_file /etc/vpnsplit/force)
	[ -f "$FULL_NFT" ] && _sm_had_full=1 || _sm_had_full=0
	[ -f /tmp/vpnsplit.active ] && _sm_had_active=1 || _sm_had_active=0
	cur_state=$(read_ifname_file /tmp/vpnsplit.active)
	_sm_rollback() {
		if [ "$_sm_had_force" = 1 ]; then
			mkdir -p /etc/vpnsplit
			printf '%s\n' "$before" > /etc/vpnsplit/force 2>/dev/null || true
		else
			rm -f /etc/vpnsplit/force 2>/dev/null || true
		fi
		if [ "$_sm_had_active" = 1 ]; then
			printf '%s\n' "$cur_state" > /tmp/vpnsplit.active 2>/dev/null || true
		else
			rm -f /tmp/vpnsplit.active 2>/dev/null || true
		fi
		if [ "$_sm_had_full" = 1 ] && [ ! -f "$FULL_NFT" ]; then
			full_on >/dev/null 2>&1 || true
		elif [ "$_sm_had_full" = 0 ] && [ -f "$FULL_NFT" ]; then
			full_off >/dev/null 2>&1 || true
		fi
	}
	if [ "$m" = full ]; then full_on || exit 1; else full_off || exit 1; fi
	mkdir -p /etc/vpnsplit
	case "$m" in
		auto|full) rm -f /etc/vpnsplit/force || { _sm_rollback; exit 1; } ;;
		*) echo "$m" > /etc/vpnsplit/force || { _sm_rollback; exit 1; } ;;
	esac
	after=$(read_ifname_file /etc/vpnsplit/force)
	rm -f "$MIGRATED_FILE" 2>/dev/null || true
	# Apply the chosen path and routing state immediately.
	now=$(date +%s)
	target_state="$cur_state"
	case "$m" in
		wan|direct) target_state="$m" ;;
		auto|full)
			all_tuns=$(list_vpns)
			if [ -z "$all_tuns" ]; then
				if [ "$m" = "auto" ]; then
					target_state="direct"
				else
					target_state=""
				fi
			else
				chosen=""
				if [ -n "$cur_state" ]; then
					case " $all_tuns " in
						*" $cur_state "*)
							if vpn_has_fresh_handshake "$cur_state"; then
								chosen="$cur_state"
							fi
							;;
					esac
				fi
				if [ -z "$chosen" ]; then
					for _t in $all_tuns; do
						if vpn_has_fresh_handshake "$_t"; then
							chosen="$_t"
							break
						fi
					done
				fi
				if [ -z "$chosen" ]; then
					if [ -n "$cur_state" ]; then
						_cs_kd=$(vpn_netdev "$cur_state" 2>/dev/null || true)
						if [ -n "$_cs_kd" ] && [ -d "/sys/class/net/$_cs_kd" ] && ! probe_required_proto "$cur_state"; then
							case " $all_tuns " in *" $cur_state "*) chosen="$cur_state" ;; esac
						fi
					fi
				fi
				if [ -z "$chosen" ]; then
					for _t in $all_tuns; do
						_t_kd=$(vpn_netdev "$_t" 2>/dev/null || true)
						if [ -n "$_t_kd" ] && [ -d "/sys/class/net/$_t_kd" ] && ! probe_required_proto "$_t"; then
							chosen="$_t"
							break
						fi
					done
				fi
				if [ -n "$chosen" ]; then
					target_state="$chosen"
				else
					# If all vpns are stopped or inactive:
					# in full mode, keep first vpn (or cur_state);
					# in auto mode, failover directly to provider (direct)
					if [ "$m" = "auto" ]; then
						target_state="direct"
					else
						case " $all_tuns " in
							*" $cur_state "*) target_state="$cur_state" ;;
							*) target_state="${all_tuns%% *}" ;;
						esac
					fi
				fi
			fi
			;;
		*) target_state="$m" ;;
	esac
	[ -n "$target_state" ] && echo "$target_state" > /tmp/vpnsplit.active
	ensure_dns_mode_sh || { _sm_rollback; echo "could not install dns-mode.sh" >&2; exit 1; }
	if [ -n "$(list_vpns)" ]; then
		ensure_vpn_scripts || { _sm_rollback; echo "could not install vpn scripts" >&2; exit 1; }
	fi
	if [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
		/etc/vpnsplit/tunnel-routes.sh >/dev/null || { _sm_rollback; echo "tunnel-routes.sh failed" >&2; exit 1; }
	fi
	if [ "$m" = "full" ] && command -v uci >/dev/null 2>&1; then
		GLOBAL_DNS=""
		[ -f /etc/vpnsplit/dns.conf ] && . /etc/vpnsplit/dns.conf
		[ -n "$GLOBAL_DNS" ] || GLOBAL_DNS=$(vpn_dns "$target_state")
		[ -n "$GLOBAL_DNS" ] || GLOBAL_DNS=$(vpn_dns)
		[ -n "$GLOBAL_DNS" ] || GLOBAL_DNS=$(wan_dns)
		if [ -n "$GLOBAL_DNS" ]; then
			uci -q delete dhcp.@dnsmasq[0].server 2>/dev/null || true
			for ns in $GLOBAL_DNS; do uci add_list dhcp.@dnsmasq[0].server="$ns" 2>/dev/null || true; done
			uci set dhcp.@dnsmasq[0].noresolv='1' 2>/dev/null || true
			uci set dhcp.@dnsmasq[0].strictorder='0' 2>/dev/null || true
			uci commit dhcp || { _sm_rollback; echo "uci commit dhcp failed" >&2; exit 1; }
			if command -v dnsmasq >/dev/null 2>&1; then
				dnsmasq --test >/dev/null 2>&1 || { _sm_rollback; echo "dnsmasq config check failed" >&2; exit 1; }
			fi
			/etc/init.d/dnsmasq restart >/dev/null 2>&1 || { _sm_rollback; echo "dnsmasq restart failed" >&2; exit 1; }
			_sm_cdir=$(dnsmasq_confdir)
			[ -d "$_sm_cdir" ] && echo "full" > "$DNS_MODE_FILE"
		else
			_existing=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null)
			if [ -z "$_existing" ]; then
				uci -q set dhcp.@dnsmasq[0].noresolv='0' 2>/dev/null || true
				uci commit dhcp || { _sm_rollback; echo "uci commit dhcp failed" >&2; exit 1; }
			fi
			if command -v dnsmasq >/dev/null 2>&1; then
				dnsmasq --test >/dev/null 2>&1 || { _sm_rollback; echo "dnsmasq config check failed" >&2; exit 1; }
			fi
			/etc/init.d/dnsmasq restart >/dev/null 2>&1 || { _sm_rollback; echo "dnsmasq restart failed" >&2; exit 1; }
			_sm_cdir=$(dnsmasq_confdir)
			[ -d "$_sm_cdir" ] && echo "full" > "$DNS_MODE_FILE"
		fi
	else
		case "$target_state" in
			wan|direct) /etc/vpnsplit/dns-mode.sh direct force >/dev/null || { _sm_rollback; echo "dns-mode.sh failed" >&2; exit 1; } ;;
			*) /etc/vpnsplit/dns-mode.sh tunnel force >/dev/null || { _sm_rollback; echo "dns-mode.sh failed" >&2; exit 1; } ;;
		esac
	fi
	sync_zapret "$target_state"
	drop_lan_flows
	if [ "$m" = full ]; then
		nft list chain inet fw4 pilot_fullvpn >/dev/null 2>&1 || { echo "full vpn chain missing" >&2; exit 1; }
		[ -f "$FULL_NFT" ] || { echo "full vpn config missing" >&2; exit 1; }
	fi
	echo "mode=$m"
	echo "state=$(read_ifname_file /tmp/vpnsplit.active)"
	is_zapret_installed && echo "zapret_installed=1" || echo "zapret_installed=0"
	pidof nfqws2 >/dev/null 2>&1 && echo "zapret=1" || echo "zapret=0"
	;;

set-wifi)
	# set-wifi <0|1>; stdin: on=0|1, ssid=..., key=...  (missing lines keep current)
	r=$1
	case "$r" in 0|1) ;; *) echo "radio must be 0 or 1" >&2; exit 1 ;; esac
	[ -n "$(uci -q get wireless.radio$r)" ] || { echo "radio$r not found" >&2; exit 1; }
	W_ON=""; W_SSID=""; W_KEY=""; HAS_SSID=0; HAS_KEY=0
	W_CH=""; W_HT=""; W_HID=""; W_ENC=""; W_TX=""; HAS_TX=0
	W_CC=""; HAS_CC=0; W_WMM=""; W_ISO=""; W_MF=""; HAS_MF=0; W_ML=""; HAS_ML=0
	W_11R=""; W_11K=""; W_11V=""; W_MD=""; HAS_MD=0; W_FTDS=""; W_FTPSK=""
	W_11W=""; HAS_11W=0; W_DLA=""; W_M2U=""; W_NOSCAN=""
	CR=$(printf '\r')
	NL='
'
	while IFS= read -r line; do
		case "$line" in *$CR) line=${line%$CR} ;; esac
		k=${line%%=*}
		v=${line#*=}
		case "$k" in
			on) W_ON=$v ;;
			ssid) W_SSID=$v; HAS_SSID=1 ;;
			key) W_KEY=$v; HAS_KEY=1 ;;
			channel) W_CH=$v ;;
			htmode) W_HT=$v ;;
			hidden) W_HID=$v ;;
			encryption) W_ENC=$v ;;
			txpower) W_TX=$v; HAS_TX=1 ;;
			country) W_CC=$v; HAS_CC=1 ;;
			wmm) W_WMM=$v ;;
			isolate) W_ISO=$v ;;
			macfilter) W_MF=$v; HAS_MF=1 ;;
			maclist) W_ML=$v; HAS_ML=1 ;;
			ieee80211r) W_11R=$v ;;
			ieee80211k) W_11K=$v ;;
			bss_transition) W_11V=$v ;;
			mobility_domain) W_MD=$v; HAS_MD=1 ;;
			ft_over_ds) W_FTDS=$v ;;
			ft_psk_generate_local) W_FTPSK=$v ;;
			ieee80211w) W_11W=$v; HAS_11W=1 ;;
			disassoc_low_ack) W_DLA=$v ;;
			multicast_to_unicast) W_M2U=$v ;;
			noscan) W_NOSCAN=$v ;;
		esac
	done
	# Validate everything before touching uci, so a bad value leaves nothing staged.
	if [ "$HAS_SSID" = 1 ]; then
		case "$W_SSID" in *"$NL"*|*"$CR"*) echo "ssid contains newlines" >&2; exit 1 ;; esac
		[ -n "$W_SSID" ] || { echo "ssid is empty" >&2; exit 1; }
		[ ${#W_SSID} -le 32 ] || { echo "ssid longer than 32 characters" >&2; exit 1; }
	fi
	if [ "$HAS_KEY" = 1 ]; then
		case "$W_KEY" in *"$NL"*|*"$CR"*) echo "password contains newlines" >&2; exit 1 ;; esac
		if [ ${#W_KEY} -eq 64 ]; then
			case "$W_KEY" in *[!0-9a-fA-F]*) echo "64-character key must be hexadecimal" >&2; exit 1 ;; esac
		else
			[ ${#W_KEY} -ge 8 ] || { echo "password shorter than 8 characters" >&2; exit 1; }
			[ ${#W_KEY} -le 63 ] || { echo "password longer than 63 characters" >&2; exit 1; }
		fi
	fi
	case "$W_CH" in ""|auto) ;; *[!0-9]*) echo "bad channel" >&2; exit 1 ;; esac
	case "$W_HT" in ""|HT20|HT40|VHT20|VHT40|VHT80|VHT160|HE20|HE40|HE80|HE160) ;; *) echo "bad channel width" >&2; exit 1 ;; esac
	case "$W_HID" in ""|0|1) ;; *) echo "bad hidden flag" >&2; exit 1 ;; esac
	case "$W_ENC" in ""|psk2|psk-mixed|sae-mixed|sae) ;; *) echo "bad encryption" >&2; exit 1 ;; esac
	case "$W_TX" in ""|[0-9]|[12][0-9]|30) ;; *) echo "bad tx power" >&2; exit 1 ;; esac
	if [ "$HAS_CC" = 1 ]; then
		W_CC=$(printf '%s' "$W_CC" | tr 'a-z' 'A-Z')
		case "$W_CC" in
			""|00|[A-Z][A-Z]) ;;
			*) echo "bad country" >&2; exit 1 ;;
		esac
	fi
	case "$W_WMM" in ""|0|1) ;; *) echo "bad wmm flag" >&2; exit 1 ;; esac
	case "$W_ISO" in ""|0|1) ;; *) echo "bad isolate flag" >&2; exit 1 ;; esac
	if [ "$HAS_MF" = 1 ]; then
		case "$W_MF" in disable|allow|deny|"") ;; *) echo "bad macfilter" >&2; exit 1 ;; esac
	fi
	if [ "$HAS_ML" = 1 ]; then
		for _wm in $W_ML; do
			valid_mac "$_wm" || { echo "bad mac" >&2; exit 1; }
		done
	fi
	case "$W_11R" in ""|0|1) ;; *) echo "bad ieee80211r flag" >&2; exit 1 ;; esac
	case "$W_11K" in ""|0|1) ;; *) echo "bad ieee80211k flag" >&2; exit 1 ;; esac
	case "$W_11V" in ""|0|1) ;; *) echo "bad bss_transition flag" >&2; exit 1 ;; esac
	if [ "$HAS_MD" = 1 ] && [ -n "$W_MD" ]; then
		case "$W_MD" in
			[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]) ;;
			*) echo "bad mobility domain" >&2; exit 1 ;;
		esac
	fi
	case "$W_FTDS" in ""|0|1) ;; *) echo "bad ft_over_ds flag" >&2; exit 1 ;; esac
	case "$W_FTPSK" in ""|0|1) ;; *) echo "bad ft_psk_generate_local flag" >&2; exit 1 ;; esac
	if [ "$HAS_11W" = 1 ]; then
		case "$W_11W" in ""|0|1|2) ;; *) echo "bad ieee80211w" >&2; exit 1 ;; esac
	fi
	case "$W_DLA" in ""|0|1) ;; *) echo "bad disassoc_low_ack flag" >&2; exit 1 ;; esac
	case "$W_M2U" in ""|0|1) ;; *) echo "bad multicast_to_unicast flag" >&2; exit 1 ;; esac
	case "$W_NOSCAN" in ""|0|1) ;; *) echo "bad noscan flag" >&2; exit 1 ;; esac
	_wifi_band=$(uci -q get wireless.radio$r.band)
	_wifi_ch=$W_CH
	[ -n "$_wifi_ch" ] || _wifi_ch=$(uci -q get wireless.radio$r.channel)
	_wifi_ht=$W_HT
	[ -n "$_wifi_ht" ] || _wifi_ht=$(uci -q get wireless.radio$r.htmode)
	wifi_width_ok "$_wifi_ch" "$_wifi_ht" "$_wifi_band" || { echo "channel and width do not match" >&2; exit 1; }
	case "$W_ON" in
		1) uci set wireless.radio$r.disabled=0 ;;
		0) uci set wireless.radio$r.disabled=1 ;;
	esac
	if [ "$HAS_SSID" = 1 ]; then
		uci set "wireless.default_radio$r.ssid=$W_SSID"
	fi
	if [ "$HAS_KEY" = 1 ]; then
		uci set "wireless.default_radio$r.key=$W_KEY"
	fi
	[ -n "$W_CH" ] && uci set wireless.radio$r.channel="$W_CH"
	[ -n "$W_HT" ] && uci set wireless.radio$r.htmode="$W_HT"
	if [ "$W_HID" = 1 ]; then uci set wireless.default_radio$r.hidden=1; elif [ "$W_HID" = 0 ]; then uci -q delete wireless.default_radio$r.hidden; fi
	[ -n "$W_ENC" ] && uci set wireless.default_radio$r.encryption="$W_ENC"
	if [ "$HAS_TX" = 1 ]; then
		if [ -n "$W_TX" ]; then uci set wireless.radio$r.txpower="$W_TX"; else uci -q delete wireless.radio$r.txpower; fi
	fi
	if [ "$HAS_CC" = 1 ]; then
		if [ -n "$W_CC" ]; then uci set wireless.radio$r.country="$W_CC"; else uci -q delete wireless.radio$r.country; fi
	fi
	[ -n "$W_WMM" ] && uci set wireless.default_radio$r.wmm="$W_WMM"
	[ -n "$W_ISO" ] && uci set wireless.default_radio$r.isolate="$W_ISO"
	if [ "$HAS_MF" = 1 ]; then
		if [ -z "$W_MF" ] || [ "$W_MF" = disable ]; then
			uci -q delete wireless.default_radio$r.macfilter
		else
			uci set wireless.default_radio$r.macfilter="$W_MF"
		fi
	fi
	if [ "$HAS_ML" = 1 ]; then
		uci -q delete wireless.default_radio$r.maclist
		for _wm in $W_ML; do
			uci add_list wireless.default_radio$r.maclist="$_wm"
		done
	fi
	[ -n "$W_11R" ] && uci set wireless.default_radio$r.ieee80211r="$W_11R"
	[ -n "$W_11K" ] && uci set wireless.default_radio$r.ieee80211k="$W_11K"
	[ -n "$W_11V" ] && uci set wireless.default_radio$r.bss_transition="$W_11V"
	if [ "$HAS_MD" = 1 ]; then
		if [ -n "$W_MD" ]; then uci set wireless.default_radio$r.mobility_domain="$W_MD"; else uci -q delete wireless.default_radio$r.mobility_domain; fi
	fi
	[ -n "$W_FTDS" ] && uci set wireless.default_radio$r.ft_over_ds="$W_FTDS"
	[ -n "$W_FTPSK" ] && uci set wireless.default_radio$r.ft_psk_generate_local="$W_FTPSK"
	if [ "$HAS_11W" = 1 ]; then
		if [ -n "$W_11W" ]; then uci set wireless.default_radio$r.ieee80211w="$W_11W"; else uci -q delete wireless.default_radio$r.ieee80211w; fi
	fi
	[ -n "$W_DLA" ] && uci set wireless.default_radio$r.disassoc_low_ack="$W_DLA"
	[ -n "$W_M2U" ] && uci set wireless.default_radio$r.multicast_to_unicast="$W_M2U"
	[ -n "$W_NOSCAN" ] && uci set wireless.radio$r.noscan="$W_NOSCAN"
	save_backup_uci wireless
	uci commit wireless
	wifi reload >/dev/null 2>&1
	echo ok
	;;

set-hostname)
	n=$1
	case "$n" in
		""|*[!A-Za-z0-9-]*) echo "name: latin letters, digits and dash only" >&2; exit 1 ;;
	esac
	uci set system.@system[0].hostname="$n"
	uci commit system
	echo "$n" > /proc/sys/kernel/hostname
	/etc/init.d/system reload >/dev/null 2>&1
	echo ok
	;;

set-timezone)
	# set-timezone <zonename> <posix tz>
	zn=$1
	tz=$2
	[ -n "$zn" ] && [ -n "$tz" ] || { echo "zonename and tz are required" >&2; exit 1; }
	ctl_migrate_zones
	uci set system.@system[0].zonename="$zn"
	uci set system.@system[0].timezone="$tz"
	uci commit system
	/etc/init.d/system reload >/dev/null 2>&1
	echo "$tz" > /tmp/TZ
	echo "router_time=$(date '+%H:%M %d.%m.%Y')"
	;;

restart-wifi)
	wifi reload >/dev/null 2>&1
	echo ok
	;;

reboot)
	( sleep 2; reboot ) >/dev/null 2>&1 &
	echo ok
	;;

safe-arm)
	# safe-arm <seconds> <config>...; stdin: one line describing the change.
	# Snapshots the configs and rolls them back unless safe-confirm comes in time.
	# Uses monotonic /proc/uptime when available so NTP clock jumps never trigger premature rollback.
	_mono_now() {
		if [ -r /proc/uptime ]; then
			IFS=. read -r _up _rest < /proc/uptime
			echo "${_up:-0}"
		else
			date +%s
		fi
	}
	s=$1
	[ -n "$s" ] && shift
	case "$s" in ""|*[!0-9]*) echo "seconds must be a number" >&2; exit 1 ;; esac
	[ "$s" -ge 20 ] && [ "$s" -le 600 ] || { echo "seconds must be 20..600" >&2; exit 1; }
	[ $# -gt 0 ] || { echo "no configs given" >&2; exit 1; }
	for c in "$@"; do
		case "$c" in network|wireless|dhcp|system|upnpd|firewall|rules|xray|scripts) ;; *) echo "config $c cannot be guarded" >&2; exit 1 ;; esac
	done
	_rpcd_snap="${PILOT_RPCD_SNAPSHOT_DIR:-/var/run/rpcd/snapshot-files}"
	if [ -d "$_rpcd_snap" ]; then
		echo "LuCI rollback is pending ($_rpcd_snap exists); confirm or revert in LuCI first" >&2
		exit 1
	fi
	umask 077
	mkdir -p "$SAFE_DIR"
	chmod 700 "$SAFE_DIR"
	# The first snapshot wins: several changes in a row roll back to where they started.
	for c in "$@"; do
		if [ "$c" = rules ]; then
			: > "$SAFE_DIR/side.rules.flag"
			_sa_cdir=$(dnsmasq_confdir)
			for _rf in \
				"ud:${_sa_cdir}/user-direct.conf" \
				"uv:${_sa_cdir}/user-vpn.conf" \
				"dp:${_sa_cdir}/direct-psn.conf" \
				"bp:${_sa_cdir}/bypass-vpn-domains.conf" \
				"udi:/etc/vpnsplit/user-direct-ips" \
				"uvi:/etc/vpnsplit/user-vpn-ips" \
				"bdi:/etc/vpnsplit/builtin-direct-ips"; do
				_rk=${_rf%%:*}; _rp=${_rf#*:}
				if [ ! -f "$SAFE_DIR/side.rules.$_rk" ] && [ ! -f "$SAFE_DIR/side.rules.$_rk.absent" ]; then
					[ -f "$_rp" ] && cp -p "$_rp" "$SAFE_DIR/side.rules.$_rk" || : > "$SAFE_DIR/side.rules.$_rk.absent"
				fi
			done
			if [ ! -d "$SAFE_DIR/side.rule-sources" ] && [ ! -f "$SAFE_DIR/side.rule-sources.absent" ]; then
				[ -d /etc/vpnsplit/rule-sources ] && cp -r /etc/vpnsplit/rule-sources "$SAFE_DIR/side.rule-sources" || : > "$SAFE_DIR/side.rule-sources.absent"
			fi
			if [ ! -f "$SAFE_DIR/side.lists" ]; then
				_rules_snap_tree /etc/vpnsplit/prefix-files "$SAFE_DIR/side.prefix-files"
				_rules_snap_tree /etc/vpnsplit/name-files "$SAFE_DIR/side.name-files"
				_rules_snap_name_confs "$SAFE_DIR/side.pilot-names"
				: > "$SAFE_DIR/side.lists"
			fi
			continue
		fi
		if [ "$c" = scripts ]; then
			: > "$SAFE_DIR/side.scripts.flag"
			for _sf in \
				"rt:/etc/vpnsplit/route.sh" \
				"tr:/etc/vpnsplit/tunnel-routes.sh" \
				"bp:/etc/hotplug.d/iface/30-pc-bypass"; do
				_sk=${_sf%%:*}; _sp=${_sf#*:}
				if [ ! -f "$SAFE_DIR/side.scripts.$_sk" ] && [ ! -f "$SAFE_DIR/side.scripts.$_sk.absent" ]; then
					[ -f "$_sp" ] && { cp -p "$_sp" "$SAFE_DIR/side.scripts.$_sk"; chmod 600 "$SAFE_DIR/side.scripts.$_sk"; } || : > "$SAFE_DIR/side.scripts.$_sk.absent"
				fi
			done
			if [ ! -f "$SAFE_DIR/side.scripts.custom" ] && [ ! -f "$SAFE_DIR/side.scripts.custom.absent" ]; then
				[ -f "$CUSTOM_SCRIPTS_FILE" ] && { cp -p "$CUSTOM_SCRIPTS_FILE" "$SAFE_DIR/side.scripts.custom"; chmod 600 "$SAFE_DIR/side.scripts.custom"; } || : > "$SAFE_DIR/side.scripts.custom.absent"
			fi
			continue
		fi
		if [ ! -f "$SAFE_DIR/$c.cfg" ] && [ -f "/etc/config/$c" ]; then
			cp "/etc/config/$c" "$SAFE_DIR/$c.cfg"
			chmod 600 "$SAFE_DIR/$c.cfg"
		fi
		if [ "$c" = xray ]; then
			if [ ! -f "$SAFE_DIR/side.xray-config" ] && [ ! -f "$SAFE_DIR/side.xray-config.absent" ]; then
				[ -f /etc/xray/config.json ] && { cp -p /etc/xray/config.json "$SAFE_DIR/side.xray-config"; chmod 600 "$SAFE_DIR/side.xray-config"; } || : > "$SAFE_DIR/side.xray-config.absent"
			fi
		fi
		if [ "$c" = dhcp ]; then
			_LEASES=${PILOT_DHCP_LEASES:-/tmp/dhcp.leases}
			if [ ! -f "$SAFE_DIR/side.names" ] && [ ! -f "$SAFE_DIR/side.names.absent" ]; then
				[ -f "$NAMES" ] && cp "$NAMES" "$SAFE_DIR/side.names" || : > "$SAFE_DIR/side.names.absent"
			fi
			if [ ! -f "$SAFE_DIR/side.mdns" ] && [ ! -f "$SAFE_DIR/side.mdns.absent" ]; then
				[ -f "$MDNS_CACHE" ] && cp "$MDNS_CACHE" "$SAFE_DIR/side.mdns" || : > "$SAFE_DIR/side.mdns.absent"
			fi
			if [ ! -f "$SAFE_DIR/side.leases" ] && [ ! -f "$SAFE_DIR/side.leases.absent" ]; then
				[ -f "$_LEASES" ] && cp "$_LEASES" "$SAFE_DIR/side.leases" || : > "$SAFE_DIR/side.leases.absent"
			fi
			if [ ! -f "$SAFE_DIR/side.bypass" ] && [ ! -f "$SAFE_DIR/side.bypass.absent" ]; then
				_BYPASS_F=/etc/hotplug.d/iface/30-pc-bypass
				[ -f "$_BYPASS_F" ] && cp "$_BYPASS_F" "$SAFE_DIR/side.bypass" || : > "$SAFE_DIR/side.bypass.absent"
			fi
		fi
	done
	head -c 300 | tr -d '\r' | grep . >> $SAFE_DIR/titles
	for _sf_item in "$SAFE_DIR"/*; do
		[ -d "$_sf_item" ] && chmod 700 "$_sf_item" || { [ -f "$_sf_item" ] && chmod 600 "$_sf_item"; }
	done 2>/dev/null || true
	# Migrate an active legacy epoch-based timer before switching to monotonic uptime.
	if [ -f "$SAFE_DIR/deadline" ] && [ ! -f "$SAFE_DIR/deadline_mono" ]; then
		rm -f "$SAFE_DIR/deadline" "$SAFE_DIR/timer"
	fi
	if [ ! -f "$SAFE_DIR/token" ]; then
		_tok=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || echo "$$-$(_mono_now)-$(date +%s)")
		printf '%s\n' "$_tok" > "$SAFE_DIR/token"
		chmod 600 "$SAFE_DIR/token"
	else
		_tok=$(cat "$SAFE_DIR/token" 2>/dev/null)
	fi
	echo $(( $(_mono_now) + s )) > "$SAFE_DIR/deadline_mono"
	chmod 600 "$SAFE_DIR/deadline_mono"
	pid=$(cat $SAFE_DIR/timer 2>/dev/null)
	if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
		PILOT_CLIENT=router setsid sh "$0" safe-timer "$_tok" </dev/null >/dev/null 2>&1 &
	fi
	echo "remaining=$s"
	;;

safe-timer)
	_mono_now() {
		if [ -r /proc/uptime ]; then
			IFS=. read -r _up _rest < /proc/uptime
			echo "${_up:-0}"
		else
			date +%s
		fi
	}
	_tok=$1
	[ -n "$_tok" ] && [ "$(cat "$SAFE_DIR/token" 2>/dev/null)" = "$_tok" ] || exit 0
	echo $$ > "$SAFE_DIR/timer"
	chmod 600 "$SAFE_DIR/timer" 2>/dev/null || true
	# A timer left over from an earlier round sees someone else's pid or token and leaves.
	while [ "$(cat "$SAFE_DIR/timer" 2>/dev/null)" = "$$" ] && [ "$(cat "$SAFE_DIR/token" 2>/dev/null)" = "$_tok" ]; do
		d=$(cat "$SAFE_DIR/deadline_mono" 2>/dev/null)
		if [ -n "$d" ] && [ "$(_mono_now)" -ge "$d" ]; then
			sh "$0" safe-rollback timer "$_tok" >/dev/null 2>&1
			exit 0
		fi
		sleep 1
	done
	;;

safe-confirm)
	# Racing a rollback: whoever renames the directory first wins.
	_done="$SAFE_DIR.done.$$"
	mv $SAFE_DIR "$_done" 2>/dev/null || { echo "nothing pending"; exit 0; }
	if [ -f "$_done/side.scripts.flag" ]; then
		# OpenWrt hotplug-call sources every file in /etc/hotplug.d/iface/*,
		# so archive the confirmed .pre-pilot copy out of hotplug.d.
		if [ -f /etc/hotplug.d/iface/30-pc-bypass.pre-pilot ]; then
			ensure_backup_dir
			mv -f /etc/hotplug.d/iface/30-pc-bypass.pre-pilot /root/pilot-backups/30-pc-bypass.pre-pilot 2>/dev/null && chmod 600 /root/pilot-backups/30-pc-bypass.pre-pilot 2>/dev/null || rm -f /etc/hotplug.d/iface/30-pc-bypass.pre-pilot
		fi
		chmod 600 /etc/vpnsplit/route.sh.pre-pilot /etc/vpnsplit/tunnel-routes.sh.pre-pilot 2>/dev/null || true
	fi
	rm -rf "$_done" "$DM_DL_DIR" "$DM_BAK_DIR"
	logger -t pilot "changes confirmed"
	echo ok
	;;

safe-rollback)
	if [ "$1" = timer ] && [ -f "$SAFE_DIR/token" ] && [ "$(cat "$SAFE_DIR/token" 2>/dev/null)" != "$2" ]; then
		echo "nothing pending"
		exit 0
	fi
	R="$SAFE_DIR.run.$$"
	mv $SAFE_DIR "$R" 2>/dev/null || { echo "nothing pending"; exit 0; }
	changed=""
	for f in "$R"/*.cfg; do
		[ -f "$f" ] || continue
		c=${f##*/}; c=${c%.cfg}
		uci -q revert "$c"
		if [ "$(md5sum < "$f")" != "$(md5sum < /etc/config/$c)" ]; then
			cp "$f" /etc/config/$c
			changed="$changed $c"
		fi
	done
	if [ -f "$R/side.names" ]; then
		cp "$R/side.names" "$NAMES"
	elif [ -f "$R/side.names.absent" ]; then
		rm -f "$NAMES"
	fi
	if [ -f "$R/side.mdns" ]; then
		cp "$R/side.mdns" "$MDNS_CACHE"
	elif [ -f "$R/side.mdns.absent" ]; then
		rm -f "$MDNS_CACHE"
	fi
	_LEASES=${PILOT_DHCP_LEASES:-/tmp/dhcp.leases}
	if [ -f "$R/side.leases" ]; then
		if [ ! -f "$_LEASES" ] || [ "$(md5sum < "$R/side.leases")" != "$(md5sum < "$_LEASES")" ]; then
			/etc/init.d/dnsmasq stop >/dev/null 2>&1
			cp "$R/side.leases" "$_LEASES"
			/etc/init.d/dnsmasq start >/dev/null 2>&1
		fi
	elif [ -f "$R/side.leases.absent" ]; then
		rm -f "$_LEASES"
	fi
	_rb_sysupgrade_needed=0
	_BYPASS_F=/etc/hotplug.d/iface/30-pc-bypass
	if [ -f "$R/side.bypass" ]; then
		_rb_sysupgrade_needed=1
		if [ ! -f "$_BYPASS_F" ] || [ "$(md5sum < "$R/side.bypass")" != "$(md5sum < "$_BYPASS_F")" ]; then
			_CUR_BY=$(_pilot_extract_bypass_ips "$_BYPASS_F")
			_RESTORE_BY=$(_pilot_extract_bypass_ips "$R/side.bypass")
			cp "$R/side.bypass" "$_BYPASS_F"
			for _bip in $_RESTORE_BY; do
				case " $_CUR_BY " in *" $_bip "*) continue ;; esac
				valid_ipv4 "$_bip" && ip rule add from "$_bip/32" table 200 >/dev/null 2>&1
			done
		fi
	elif [ -f "$R/side.bypass.absent" ]; then
		_rb_sysupgrade_needed=1
		if [ -f "$_BYPASS_F" ]; then
			_CUR_BY=$(_pilot_extract_bypass_ips "$_BYPASS_F")
			for _bip in $_CUR_BY; do
				valid_ipv4 "$_bip" || continue
				ip rule del from "$_bip/32" table 200 >/dev/null 2>&1 || true
				ip rule del from "$_bip" table 200 >/dev/null 2>&1 || true
			done
		fi
		rm -f "$_BYPASS_F"
	fi
	_dnsmasq_restore_err=0
	if [ -f "$R/dnsmasq-rollback" ]; then
		if dnsmasq_install_restore; then
			rm -rf "$DM_DL_DIR" "$DM_BAK_DIR"
			rm -f "$R/dnsmasq-rollback" 2>/dev/null || true
		else
			_dnsmasq_restore_err=1
		fi
		changed="$changed dhcp"
	fi
	_rules_changed=0
	if [ -f "$R/side.rules.flag" ]; then
		_rules_changed=1
		_rb_sysupgrade_needed=1
		_sr_cdir=$(dnsmasq_confdir)
		for _rf in \
			"ud:${_sr_cdir}/user-direct.conf" \
			"uv:${_sr_cdir}/user-vpn.conf" \
			"dp:${_sr_cdir}/direct-psn.conf" \
			"bp:${_sr_cdir}/bypass-vpn-domains.conf" \
			"udi:/etc/vpnsplit/user-direct-ips" \
			"uvi:/etc/vpnsplit/user-vpn-ips" \
			"bdi:/etc/vpnsplit/builtin-direct-ips"; do
			_rk=${_rf%%:*}; _rp=${_rf#*:}
			if [ -f "$R/side.rules.$_rk" ]; then
				cp -p "$R/side.rules.$_rk" "$_rp"
			elif [ -f "$R/side.rules.$_rk.absent" ]; then
				rm -f "$_rp"
			fi
		done
		if [ -d "$R/side.rule-sources" ]; then
			rm -rf /etc/vpnsplit/rule-sources
			cp -r "$R/side.rule-sources" /etc/vpnsplit/rule-sources
			chmod 700 /etc/vpnsplit/rule-sources 2>/dev/null || true
			chmod 600 /etc/vpnsplit/rule-sources/*.src 2>/dev/null || true
		elif [ -f "$R/side.rule-sources.absent" ]; then
			rm -rf /etc/vpnsplit/rule-sources
		fi
		_rules_restore_lists "$R"
		if ! dnsmasq_supports_nftset; then
			dnsmasq_stash_nftset_files 1
			dnsmasq_write_nftset_cache 0
		fi
		nft flush set inet fw4 direct4 2>/dev/null || true
		nft flush set inet fw4 vpn4 2>/dev/null || true
		_rb_dir=$(cat /etc/vpnsplit/user-direct-ips /etc/vpnsplit/builtin-direct-ips 2>/dev/null | tr '\n' ' ')
		if [ ! -f "$FULL_NFT" ] && [ -n "$(printf '%s' "$_rb_dir" | tr -d ' ')" ]; then
			_rb_csv=$(printf '%s' $_rb_dir | tr ' ' ',')
			nft add element inet fw4 direct4 "{ $_rb_csv }" 2>/dev/null || true
		fi
		_rb_vpn=$(cat /etc/vpnsplit/user-vpn-ips 2>/dev/null | tr '\n' ' ')
		if [ -n "$(printf '%s' "$_rb_vpn" | tr -d ' ')" ]; then
			_rbv_csv=$(printf '%s' $_rb_vpn | tr ' ' ',')
			nft add element inet fw4 vpn4 "{ $_rbv_csv }" 2>/dev/null || true
		fi
		changed="$changed rules"
	fi
	if [ -f "$R/side.xray-config" ]; then
		if [ ! -f /etc/xray/config.json ] || [ "$(md5sum < "$R/side.xray-config")" != "$(md5sum < /etc/xray/config.json)" ]; then
			mkdir -p /etc/xray 2>/dev/null || true
			cp -p "$R/side.xray-config" /etc/xray/config.json
			chmod 600 /etc/xray/config.json
			changed="$changed xray"
		fi
	elif [ -f "$R/side.xray-config.absent" ] && [ -f /etc/xray/config.json ]; then
		rm -f /etc/xray/config.json
		changed="$changed xray"
	fi
	if [ -f "$R/side.scripts.flag" ]; then
		_rb_sysupgrade_needed=1
		for _sf in \
			"rt:/etc/vpnsplit/route.sh" \
			"tr:/etc/vpnsplit/tunnel-routes.sh" \
			"bp:/etc/hotplug.d/iface/30-pc-bypass"; do
			_sk=${_sf%%:*}; _sp=${_sf#*:}
			_rb_use_pre=0
			if [ -f "${_sp}.pre-pilot" ]; then
				if [ ! -f "$R/side.scripts.upgraded" ] || grep -qxF "$_sp" "$R/side.scripts.upgraded" 2>/dev/null; then
					_rb_use_pre=1
				fi
			fi
			_rb_cur_by=""
			[ "$_sk" = bp ] && [ -f "$_sp" ] && _rb_cur_by=$(_pilot_extract_bypass_ips "$_sp")
			if [ "$_rb_use_pre" = 1 ]; then
				mv -f "${_sp}.pre-pilot" "$_sp"
				chmod 755 "$_sp" 2>/dev/null || true
			elif [ -f "$R/side.scripts.$_sk" ]; then
				cp -p "$R/side.scripts.$_sk" "$_sp"
				chmod 755 "$_sp" 2>/dev/null || true
				rm -f "${_sp}.pre-pilot" 2>/dev/null || true
			elif [ -f "$R/side.scripts.$_sk.absent" ]; then
				rm -f "$_sp" "${_sp}.pre-pilot"
			fi
			if [ "$_sk" = bp ] && [ -f "$_sp" ]; then
				_rb_rest_by=$(_pilot_extract_bypass_ips "$_sp")
				for _bip in $_rb_rest_by; do
					case " $_rb_cur_by " in *" $_bip "*) continue ;; esac
					valid_ipv4 "$_bip" && ip rule add from "$_bip/32" table 200 >/dev/null 2>&1 || true
				done
			fi
		done
		if [ -f "$R/side.scripts.custom" ]; then
			_rb_um=$(umask); umask 077
			cp -p "$R/side.scripts.custom" "$CUSTOM_SCRIPTS_FILE"
			chmod 600 "$CUSTOM_SCRIPTS_FILE" 2>/dev/null || true
			umask "$_rb_um"
		elif [ -f "$R/side.scripts.custom.absent" ]; then
			rm -f "$CUSTOM_SCRIPTS_FILE"
		fi
		changed="$changed scripts"
	fi
	if [ "${_dnsmasq_restore_err:-0}" = 1 ]; then
		_rb_um=$(umask)
		umask 077
		mkdir -p "$SAFE_DIR" 2>/dev/null || true
		mv -f "$R/dnsmasq-rollback" "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || : > "$SAFE_DIR/dnsmasq-rollback"
		chmod 700 "$SAFE_DIR" 2>/dev/null || true
		chmod 600 "$SAFE_DIR/dnsmasq-rollback" 2>/dev/null || true
		umask "$_rb_um"
	fi
	rm -rf "$R"
	rm -f /tmp/pilot-tuns.cache "$IFACE_FILE" 2>/dev/null
	# Drop managed sysupgrade.conf lines only when rollback touched scripts/rules/bypass.
	_rb_sync_err=0
	if [ "$_rb_sysupgrade_needed" = 1 ]; then
		sync_sysupgrade_conf || _rb_sync_err=1
	fi
	# Reload services in dependency order (network before firewall/dhcp).
	_rb_reload_err=0
	[ "${_dnsmasq_restore_err:-0}" = 1 ] && _rb_reload_err=1
	for c in network firewall wireless dhcp system upnpd rules xray scripts; do
		case " $changed " in *" $c "*) ;; *) continue ;; esac
		case "$c" in
			scripts)
				[ -x /etc/vpnsplit/route.sh ] && /etc/vpnsplit/route.sh >/dev/null 2>&1 || true
				[ -x /etc/vpnsplit/tunnel-routes.sh ] && [ -n "$(list_vpns)" ] && /etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
				[ -x /etc/hotplug.d/iface/30-pc-bypass ] && ACTION=ifup /etc/hotplug.d/iface/30-pc-bypass >/dev/null 2>&1 || true
				;;
			wireless) wifi reload >/dev/null 2>&1 ;;
			network) trigger_config_change network || _rb_reload_err=1 ;;
			dhcp) /etc/init.d/dnsmasq reload >/dev/null 2>&1 ;;
			rules)
				/etc/init.d/dnsmasq restart >/dev/null 2>&1
				[ -x /etc/vpnsplit/tunnel-routes.sh ] && /etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
				;;
			firewall)
				trigger_config_change firewall || _rb_reload_err=1
				prefix_restore_rules wait || true
				;;
			system)
				uci -q get system.@system[0].hostname > /proc/sys/kernel/hostname
				uci -q get system.@system[0].timezone > /tmp/TZ
				/etc/init.d/system reload >/dev/null 2>&1
				;;
			upnpd)
				if [ "$(uci -q get upnpd.config.enabled)" = 1 ]; then
					/etc/init.d/miniupnpd enable >/dev/null 2>&1; /etc/init.d/miniupnpd restart >/dev/null 2>&1
				else
					/etc/init.d/miniupnpd stop >/dev/null 2>&1; /etc/init.d/miniupnpd disable >/dev/null 2>&1
				fi
				;;
			xray)
				if [ -f /etc/xray/config.json ] && [ "$(uci -q get xray.enabled.enabled 2>/dev/null)" = "1" ]; then
					/etc/init.d/xray reload >/dev/null 2>&1 || /etc/init.d/xray restart >/dev/null 2>&1 || true
				else
					/etc/init.d/xray stop >/dev/null 2>&1 || true
				fi
				;;
		esac
	done
	changed=$(echo $changed)
	logger -t pilot "rolled back by ${1:-app}: ${changed:-nothing had changed}"
	echo "rolled_back=$changed"
	if [ "$_rb_reload_err" != 0 ]; then
		echo "rollback reload failed" >&2
		exit 1
	fi
	if [ "$_rb_sync_err" != 0 ]; then
		echo "sysupgrade.conf update failed" >&2
		exit 1
	fi
	;;

safe-status)
	_mono_now() {
		if [ -r /proc/uptime ]; then
			IFS=. read -r _up _rest < /proc/uptime
			echo "${_up:-0}"
		else
			date +%s
		fi
	}
	if [ -d $SAFE_DIR ]; then
		if [ -f "$SAFE_DIR/deadline_mono" ]; then
			d=$(cat "$SAFE_DIR/deadline_mono" 2>/dev/null)
			echo "armed=1"
			echo "remaining=$(( ${d:-0} - $(_mono_now) ))"
		elif [ -f "$SAFE_DIR/deadline" ]; then
			d=$(cat "$SAFE_DIR/deadline" 2>/dev/null)
			echo "armed=1"
			echo "remaining=$(( ${d:-0} - $(date +%s) ))"
		else
			echo "armed=1"
			echo "remaining=0"
		fi
		sed 's/^/title=/' $SAFE_DIR/titles 2>/dev/null
	else
		echo "armed=0"
	fi
	;;

iface-state)
	# No arguments: read the one shared file. Nothing is rewritten.
	if [ -z "$1" ]; then
		[ -f "$IFACE_FILE" ] && cat "$IFACE_FILE"
		exit 0
	fi
	# The rewrite names the router and exactly one port.
	if [ -z "$2" ] || [ -n "$3" ]; then
		echo "router and one port" >&2
		exit 1
	fi
	iface_state_replace "$1" "$2" || exit 1
	echo ok
	;;

iface-live)
	if [ -z "$1" ] || [ -n "$2" ]; then
		echo "one port" >&2
		exit 1
	fi
	_name=$1
	if ! valid_ifname "$_name"; then
		echo "bad interface name" >&2
		exit 1
	fi
	iface_state_load_uci
	unset IFACE_TS
	_live_line=$(iface_state_line)
	if command -v ubus >/dev/null 2>&1; then
		_ns=$(ubus call "network.interface.$_name" status 2>/dev/null)
		if [ -n "$_ns" ]; then
			_np=1
			_nu=0
			_nd=""
			if command -v jsonfilter >/dev/null 2>&1; then
				_jup=$(printf '%s\n' "$_ns" | jsonfilter -e '@.up' 2>/dev/null | head -n1)
				[ "$_jup" = "true" ] && _nu=1
				_nd=$(printf '%s\n' "$_ns" | jsonfilter -e '@.l3_device' 2>/dev/null | head -n1)
				[ -z "$_nd" ] && _nd=$(printf '%s\n' "$_ns" | jsonfilter -e '@.device' 2>/dev/null | head -n1)
			else
				case "$_ns" in
					*'"up": true'*|*'"up":true'*) _nu=1 ;;
				esac
				_nd=$(printf '%s\n' "$_ns" | awk '
					match($0, /"l3_device"[ \t]*:[ \t]*"[^"]*"/) {
						s = substr($0, RSTART, RLENGTH)
						sub(/^"l3_device"[ \t]*:[ \t]*"/, "", s)
						sub(/"$/, "", s)
						l3 = s
					}
					match($0, /"device"[ \t]*:[ \t]*"[^"]*"/) {
						s = substr($0, RSTART, RLENGTH)
						sub(/^"device"[ \t]*:[ \t]*"/, "", s)
						sub(/"$/, "", s)
						if (dev == "") dev = s
					}
					END { print (l3 != "" ? l3 : dev) }
				')
			fi
			_nd=$(iface_clean "$_nd")
		else
			_np=0
			_nu=0
			_nd=""
		fi
		_tab=$(printf '\t')
		printf '%s%snetifd_present=%s%snetifd_up=%s%snetifd_device=%s\n' \
			"$_live_line" "$_tab" "$_np" "$_tab" "$_nu" "$_tab" "$_nd"
	else
		printf '%s\n' "$_live_line"
	fi
	;;

iface-list)
	# Fetch UCI configs and vpn list ONCE (avoids ~1500+ per-interface forks on OpenWrt).
	_uci_net=$(uci -q show network 2>/dev/null)
	_uci_fw=$(uci -q show firewall 2>/dev/null)
	_uci_dhcp=$(uci -q show dhcp 2>/dev/null)
	_now_ts=$(date +%s 2>/dev/null || echo 0)
	_tuns=$(_UCI_NET_PRELOADED="$_uci_net" list_vpns)
	_tc_fp=$(vpn_cache_fingerprint)
	printf '%s|%s|%s\n' "$_now_ts" "$_tc_fp" "$_tuns" > "/tmp/pilot-tuns.cache.$$" 2>/dev/null && mv -f "/tmp/pilot-tuns.cache.$$" "/tmp/pilot-tuns.cache" 2>/dev/null || rm -f "/tmp/pilot-tuns.cache.$$" 2>/dev/null

	# Fetch ubus interface dump ONCE when available; otherwise fall back per-interface to ifstatus.
	_ubus_dump=""
	if command -v ubus >/dev/null 2>&1; then
		_ubus_dump=$(ubus call network.interface dump 2>/dev/null)
	fi

	_act_iface=""
	_cip="${SSH_CLIENT%% *}"
	[ -z "$_cip" ] && _cip="${SSH_CONNECTION%% *}"
	if [ -n "$_cip" ]; then
		_act_dev=$(ip route get "$_cip" 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n1)
		if [ -n "$_act_dev" ]; then
			if [ -n "$_ubus_dump" ] && command -v jsonfilter >/dev/null 2>&1; then
				_act_iface=$(printf '%s\n' "$_ubus_dump" | jsonfilter -e "@.interface[@.l3_device='$_act_dev'].interface" 2>/dev/null | head -n1)
				[ -z "$_act_iface" ] && _act_iface=$(printf '%s\n' "$_ubus_dump" | jsonfilter -e "@.interface[@.device='$_act_dev'].interface" 2>/dev/null | head -n1)
			fi
			if [ -z "$_act_iface" ]; then
				_act_iface=$(printf '%s\n' "$_uci_net" | awk -v want="$_act_dev" '
					function clean(s) { gsub(/\r|\t|\037/, "", s); gsub(/\047 \047/, " ", s); if (substr(s,1,1)=="\047") s=substr(s,2); if (substr(s,length(s),1)=="\047") s=substr(s,1,length(s)-1); return s }
					{
						eq = index($0, "="); if (eq == 0) next
						k = substr($0, 1, eq - 1); v = clean(substr($0, eq + 1))
						if (index(k, "network.") != 1) next
						rest = substr(k, 9); dot = index(rest, ".")
						if (dot == 0 && v == "interface") { if (!(rest in seen)) { seen[rest]=1; order[++n]=rest } }
						else if (dot > 0) {
							s = substr(rest, 1, dot - 1); o = substr(rest, dot + 1)
							if (o == "device" || (o == "ifname" && !(s in dev))) dev[s] = v
						}
					}
					END {
						for (i = 1; i <= n; i++) {
							s = order[i]; d = (s in dev && dev[s] != "") ? dev[s] : s
							if (d == want) { print s; exit }
						}
					}
				')
			fi
		fi
	fi

	_rt_all=$( (ip -4 route show 0.0.0.0/0 table main 2>/dev/null; ip route show table main 2>/dev/null; ip route show 2>/dev/null) )
	_def_dev=$(printf '%s\n' "$_rt_all" | awk '$1=="default" || $1=="0.0.0.0/0" { for (i=1; i<=NF; i++) if ($i=="dev") { print $(i+1); exit } }')
	_rt_gw=$(printf '%s\n' "$_rt_all" | awk '$1=="default" || $1=="0.0.0.0/0" { for (i=1; i<=NF; i++) if ($i=="via") { print $(i+1); exit } }')

	# Single awk pass over network/firewall/dhcp UCI:
	# 1) Atomically refreshes IFACE_FILE for all UCI interfaces with current timestamp.
	# 2) Emits one unit-separated metadata row per interface (UCI interfaces + dynamic vpns).
	_state_tmp="${IFACE_FILE}.$$"
	_meta_tmp="/tmp/pilot-ifmeta.$$"
	printf '%s\n' "$_uci_net" "$_uci_fw" "$_uci_dhcp" | awk \
		-v now_ts="$_now_ts" \
		-v tuns="$_tuns" \
		-v state_out="$_state_tmp" '
		function clean(s) {
			gsub(/\r|\t|\037/, "", s)
			gsub(/\047 \047/, " ", s)
			if (substr(s, 1, 1) == "\047") s = substr(s, 2)
			if (substr(s, length(s), 1) == "\047") s = substr(s, 1, length(s) - 1)
			return s
		}
		function valid_name(s) {
			return (length(s) >= 1 && length(s) <= 15 && s ~ /^[A-Za-z0-9_.-]+$/)
		}
		{
			eq = index($0, "=")
			if (eq == 0) next
			k = substr($0, 1, eq - 1)
			v = clean(substr($0, eq + 1))
			if (index(k, "network.") == 1) {
				rest = substr(k, 9)
				dot = index(rest, ".")
				if (dot == 0) {
					if (v == "interface" && !(rest in uci_seen)) {
						uci_seen[rest] = 1
						uci_order[++uci_n] = rest
					}
				} else {
					sec = substr(rest, 1, dot - 1)
					opt = substr(rest, dot + 1)
					pk = sec SUBSEP opt
					if (pk in net && net[pk] != "") net[pk] = net[pk] " " v
					else net[pk] = v
				}
			} else if (index(k, "firewall.") == 1) {
				rest = substr(k, 10)
				dot = index(rest, ".")
				if (dot > 0) {
					sec = substr(rest, 1, dot - 1)
					opt = substr(rest, dot + 1)
					if (!(sec in fw_seen)) { fw_seen[sec] = 1; fw_order[++fw_n] = sec }
					if (opt == "name") fw_name[sec] = v
					else if (opt == "network") fw_net[sec] = (fw_net[sec] != "" ? fw_net[sec] " " v : v)
					else if (opt == "proto") fw_proto[sec] = v
					else if (opt == "target") fw_target[sec] = v
				}
			} else if (index(k, "dhcp.") == 1) {
				rest = substr(k, 6)
				dot = index(rest, ".")
				if (dot > 0) {
					sec = substr(rest, 1, dot - 1)
					opt = substr(rest, dot + 1)
					dhcp[sec SUBSEP opt] = v
				}
			}
		}
		END {
			# Build firewall zone map (first zone matching interface wins).
			fw_any_gre = 0
			for (i = 1; i <= fw_n; i++) {
				sec = fw_order[i]
				if (fw_proto[sec] == "gre" && (fw_target[sec] == "" || fw_target[sec] == "ACCEPT")) fw_any_gre = 1
				if (fw_name[sec] == "") continue
				n = split(fw_net[sec], arr, /[ \t]+/)
				for (j = 1; j <= n; j++) {
					if (arr[j] != "" && !(arr[j] in fw_zone)) fw_zone[arr[j]] = fw_name[sec]
				}
			}
			# Write IFACE_FILE snapshot for all valid UCI network interfaces.
			if (uci_n > 0) {
				for (i = 1; i <= uci_n; i++) {
					nm = uci_order[i]
					if (!valid_name(nm)) continue
					pr = (net[nm SUBSEP "proto"] != "") ? net[nm SUBSEP "proto"] : "none"
					en = (net[nm SUBSEP "disabled"] == "1" || net[nm SUBSEP "enabled"] == "0") ? "0" : "1"
					dn = net[nm SUBSEP "dns"]; gsub(/[ \t]+/, ",", dn)
					zn = (net[nm SUBSEP "zone"] != "") ? net[nm SUBSEP "zone"] : fw_zone[nm]
					printf "name=%s\tts=%s\tproto=%s\tenabled=%s\tipaddr=%s\tnetmask=%s\tgateway=%s\tbroadcast=%s\tdns=%s\tzone=%s\tmtu=%s\tmetric=%s\tmacaddr=%s\tmssfix=%s\treqprefix=%s\tip6addr=%s\tip6gw=%s\tip6prefix=%s\tusername=%s\n", \
						nm, now_ts, pr, en, net[nm SUBSEP "ipaddr"], net[nm SUBSEP "netmask"], net[nm SUBSEP "gateway"], \
						net[nm SUBSEP "broadcast"], dn, zn, net[nm SUBSEP "mtu"], net[nm SUBSEP "metric"], \
						net[nm SUBSEP "macaddr"], net[nm SUBSEP "mssfix"], net[nm SUBSEP "reqprefix"], \
						net[nm SUBSEP "ip6addr"], net[nm SUBSEP "ip6gw"], net[nm SUBSEP "ip6prefix"], net[nm SUBSEP "username"] > state_out
				}
				close(state_out)
			}
			# Build full interface list: UCI interfaces + dynamic vpns.
			# A vpn device that a UCI interface already owns (device=xray0) is
			# the same VPN: one row, the UCI interface.
			for (i = 1; i <= uci_n; i++) {
				nm = uci_order[i]
				if (!(nm in all_seen)) { all_seen[nm] = 1; all_order[++all_n] = nm }
				od = net[nm SUBSEP "device"]
				if (od != "" && od != nm) dev_owner[od] = nm
			}
			tn = split(tuns, tarr, /[ \t]+/)
			for (i = 1; i <= tn; i++) {
				nm = tarr[i]
				if (nm in dev_owner) continue
				if (nm != "" && !(nm in all_seen)) { all_seen[nm] = 1; all_order[++all_n] = nm }
			}
			for (i = 1; i <= all_n; i++) {
				nm = all_order[i]
				dev = (net[nm SUBSEP "device"] != "") ? net[nm SUBSEP "device"] : net[nm SUBSEP "ifname"]
				zn = (fw_zone[nm] != "") ? fw_zone[nm] : net[nm SUBSEP "zone"]
				is_dhcp = (dhcp[nm SUBSEP "interface"] == nm || (dhcp[nm SUBSEP "start"] != "" && dhcp[nm SUBSEP "ignore"] != "1")) ? "1" : "0"
				uplink = (net[nm SUBSEP "interface"] != "") ? net[nm SUBSEP "interface"] : net[nm SUBSEP "pilot_uplink"]
				auto_gre = (("pilot_gre_" nm) in fw_seen) ? "1" : "0"
				printf "%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n", \
					nm, dev, net[nm SUBSEP "proto"], net[nm SUBSEP "ipaddr"], net[nm SUBSEP "netmask"], \
					net[nm SUBSEP "gateway"], net[nm SUBSEP "broadcast"], net[nm SUBSEP "dns"], \
					net[nm SUBSEP "reqprefix"], net[nm SUBSEP "ip6addr"], net[nm SUBSEP "ip6gw"], \
					net[nm SUBSEP "ip6prefix"], net[nm SUBSEP "disabled"], net[nm SUBSEP "enabled"], zn, is_dhcp, \
					net[nm SUBSEP "server"], net[nm SUBSEP "username"], uplink, net[nm SUBSEP "pppd_options"], auto_gre, fw_any_gre
			}
		}
	' > "$_meta_tmp"
	if [ -s "$_state_tmp" ]; then
		mv -f "$_state_tmp" "$IFACE_FILE" 2>/dev/null || rm -f "$_state_tmp"
	else
		rm -f "$_state_tmp" 2>/dev/null
	fi

	# Parse ubus dump into per-interface runtime unit-separated rows once when ubus succeeded.
	_rt_tmp="/tmp/pilot-ifrt.$$"
	: > "$_rt_tmp"
	if [ -n "$_ubus_dump" ]; then
		printf '%s\n' "$_ubus_dump" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk '
			function flush_cur() {
				if (cur != "") {
					printf "%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n", cur, up, ip4, mask4, gw4, bcast, ip6, gw6, uptime, err_code, l3dev, rt_proto
				}
			}
			BEGIN { in_inactive = 0; inactive_depth = 0; depth = 0 }
			{
				line = $0
				open_br = gsub(/\{/, "{", line)
				close_br = gsub(/\}/, "}", line)
				if (!in_inactive && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) {
					in_inactive = 1
					inactive_depth = depth + open_br - close_br
				}
			}
			!in_inactive && /"interface"[[:space:]]*:[[:space:]]*"/ {
				flush_cur()
				line = $0; sub(/.*"interface"[[:space:]]*:[[:space:]]*"/, "", line); sub(/".*/, "", line)
				cur = line; up = ""; ip4 = ""; mask4 = ""; gw4 = ""; bcast = ""; ip6 = ""; gw6 = ""; uptime = ""; err_code = ""; l3dev = ""; rt_proto = ""; in_err = 0
				depth += open_br - close_br
				next
			}
			cur == "" {
				depth += open_br - close_br
				if (in_inactive && depth < inactive_depth) in_inactive = 0
				next
			}
			!in_inactive && /"errors"[[:space:]]*:[[:space:]]*\[/ { in_err = 1 }
			in_err && /\]/ { in_err = 0 }
			!in_inactive && in_err && err_code == "" && /"code"[[:space:]]*:[[:space:]]*"/ {
				s = $0; sub(/.*"code"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); err_code = s
			}
			!in_inactive && up == "" && /"up"[[:space:]]*:[[:space:]]*(true|false)/ {
				if ($0 ~ /"up"[[:space:]]*:[[:space:]]*false/) up = "false"
				else if ($0 ~ /"up"[[:space:]]*:[[:space:]]*true/) up = "true"
			}
			!in_inactive && l3dev == "" && /"l3_device"[[:space:]]*:[[:space:]]*"/ {
				s = $0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3dev = s
			}
			!in_inactive && rt_proto == "" && /"proto"[[:space:]]*:[[:space:]]*"/ {
				s = $0; sub(/.*"proto"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); rt_proto = s
			}
			!in_inactive && ip4 == "" && /"address"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ {
				s = $0; sub(/.*"address"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); ip4 = s
			}
			!in_inactive && mask4 == "" && /"mask"[[:space:]]*:[[:space:]]*[0-9]+/ {
				s = $0; sub(/.*"mask"[[:space:]]*:[[:space:]]*/, "", s); sub(/[^0-9].*/, "", s); mask4 = s
			}
			!in_inactive && gw4 == "" && /"nexthop"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ {
				s = $0; sub(/.*"nexthop"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); gw4 = s
			}
			!in_inactive && bcast == "" && /"broadcast"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ {
				s = $0; sub(/.*"broadcast"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); bcast = s
			}
			!in_inactive && ip6 == "" && /"address"[[:space:]]*:[[:space:]]*"[0-9a-fA-F]*:[0-9a-fA-F:]*"/ {
				s = $0; sub(/.*"address"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); ip6 = s
			}
			!in_inactive && gw6 == "" && /"nexthop6"[[:space:]]*:[[:space:]]*"[0-9a-fA-F]*:[0-9a-fA-F:]*"/ {
				s = $0; sub(/.*"nexthop6"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); gw6 = s
			}
			!in_inactive && uptime == "" && /"uptime"[[:space:]]*:[[:space:]]*[0-9]+/ {
				s = $0; sub(/.*"uptime"[[:space:]]*:[[:space:]]*/, "", s); sub(/[^0-9].*/, "", s); uptime = s
			}
			{
				depth += open_br - close_br
				if (in_inactive && depth < inactive_depth) in_inactive = 0
			}
			END { flush_cur() }
		' > "$_rt_tmp"
	fi

	_first_iface=1
	_log_tail=""
	_log_loaded=0
	_sep=$(printf '\037')
	printf '['
	while IFS=$_sep read -r _name _dev _proto _ip _mask _gw _bcast _dns_list _reqprefix _ip6addr _ip6gw _ip6prefix _disabled _enabled _zone _is_dhcp _if_server _if_user _if_uplink _if_pppd_opts _if_auto_gre _fw_any_gre; do
		[ -n "$_name" ] || continue
		if [ -z "$_dev" ]; then
			if [ "$_name" = "loopback" ]; then _dev="lo"
			elif [ -d "/sys/class/net/$_name" ]; then _dev="$_name"
			fi
		fi

		if [ -z "$_proto" ]; then
			case " $_tuns " in
				*" $_name "*)
					if awg show "$_name" >/dev/null 2>&1; then _proto="amneziawg"
					else _proto="wireguard"
					fi
					;;
				*) _proto="none" ;;
			esac
		fi

		if [ -n "$_ip" ]; then
			_first_ip="${_ip%% *}"
			case "$_first_ip" in
				*/*)
					_ip_part="${_first_ip%%/*}"
					_mask_part="${_first_ip#*/}"
					if valid_ipv4 "$_ip_part"; then
						_ip="$_ip_part"
						if [ -z "$_mask" ]; then
							if valid_ipv4 "$_mask_part"; then
								_mask="$_mask_part"
							else
								_calc_mask=$(cidr_to_netmask "$_mask_part")
								[ -n "$_calc_mask" ] && _mask="$_calc_mask"
							fi
						fi
					fi
					;;
				*)
					valid_ipv4 "$_first_ip" && _ip="$_first_ip"
					;;
			esac
		fi
		valid_ipv4 "$_ip" && _uci_ip="$_ip" || _uci_ip=""
		_uptime="null"
		_is_up="true"
		if [ "$_disabled" = "1" ] || [ "$_enabled" = "0" ]; then
			_is_up="false"
		fi

		_is_vpn_proto=0
		case "$_proto" in
			amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray|AMNEZIAWG|WIREGUARD|OPENVPN|PPTP|L2TP|XRAY) _is_vpn_proto=1 ;;
		esac

		# Runtime fields from single ubus dump, or single-awk ifstatus fallback when ubus is absent.
		_rt_line=""
		if [ -s "$_rt_tmp" ]; then
			_rt_line=$(awk -F'\037' -v target="$_name" '$1==target { print; exit }' "$_rt_tmp")
		fi
		if [ -z "$_rt_line" ] && [ -z "$_ubus_dump" ]; then
			_ifstat=$(ifstatus "$_name" 2>/dev/null)
			if [ -n "$_ifstat" ]; then
				_rt_line=$(printf '%s\n' "$_ifstat" | sed 's/[{},[]/&\n/g; s/]/\n]/g' | awk -v cur="$_name" '
					BEGIN { in_inactive = 0; inactive_depth = 0; depth = 0 }
					{
						line = $0
						open_br = gsub(/\{/, "{", line)
						close_br = gsub(/\}/, "}", line)
						if (!in_inactive && $0 ~ /"inactive"[[:space:]]*:[[:space:]]*\{/) {
							in_inactive = 1
							inactive_depth = depth + open_br - close_br
						}
					}
					!in_inactive && /"errors"[[:space:]]*:[[:space:]]*\[/ { in_err = 1 }
					in_err && /\]/ { in_err = 0 }
					!in_inactive && in_err && err_code == "" && /"code"[[:space:]]*:[[:space:]]*"/ {
						s = $0; sub(/.*"code"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); err_code = s
					}
					!in_inactive && up == "" && /"up"[[:space:]]*:[[:space:]]*(true|false)/ {
						if ($0 ~ /"up"[[:space:]]*:[[:space:]]*false/) up = "false"
						else if ($0 ~ /"up"[[:space:]]*:[[:space:]]*true/) up = "true"
					}
					!in_inactive && l3dev == "" && /"l3_device"[[:space:]]*:[[:space:]]*"/ {
						s = $0; sub(/.*"l3_device"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); l3dev = s
					}
					!in_inactive && rt_proto == "" && /"proto"[[:space:]]*:[[:space:]]*"/ {
						s = $0; sub(/.*"proto"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); rt_proto = s
					}
					!in_inactive && ip4 == "" && /"address"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ {
						s = $0; sub(/.*"address"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); ip4 = s
					}
					!in_inactive && mask4 == "" && /"mask"[[:space:]]*:[[:space:]]*[0-9]+/ {
						s = $0; sub(/.*"mask"[[:space:]]*:[[:space:]]*/, "", s); sub(/[^0-9].*/, "", s); mask4 = s
					}
					!in_inactive && gw4 == "" && /"nexthop"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ {
						s = $0; sub(/.*"nexthop"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); gw4 = s
					}
					!in_inactive && bcast == "" && /"broadcast"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ {
						s = $0; sub(/.*"broadcast"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); bcast = s
					}
					!in_inactive && ip6 == "" && /"address"[[:space:]]*:[[:space:]]*"[0-9a-fA-F]*:[0-9a-fA-F:]*"/ {
						s = $0; sub(/.*"address"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); ip6 = s
					}
					!in_inactive && gw6 == "" && /"nexthop6"[[:space:]]*:[[:space:]]*"[0-9a-fA-F]*:[0-9a-fA-F:]*"/ {
						s = $0; sub(/.*"nexthop6"[[:space:]]*:[[:space:]]*"/, "", s); sub(/".*/, "", s); gw6 = s
					}
					!in_inactive && uptime == "" && /"uptime"[[:space:]]*:[[:space:]]*[0-9]+/ {
						s = $0; sub(/.*"uptime"[[:space:]]*:[[:space:]]*/, "", s); sub(/[^0-9].*/, "", s); uptime = s
					}
					{
						depth += open_br - close_br
						if (in_inactive && depth < inactive_depth) in_inactive = 0
					}
					END { printf "%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n", cur, up, ip4, mask4, gw4, bcast, ip6, gw6, uptime, err_code, l3dev, rt_proto }
				')
			fi
		fi
		_err_code=""
		_stat_l3dev=""
		if [ -n "$_rt_line" ] || [ -n "$_ubus_dump" ]; then
			if [ "$_is_vpn_proto" = 0 ]; then
				_ip=""; _mask=""; _gw=""; _bcast=""
				case "$_proto" in
					dhcpv6|pppoe) _ip6addr=""; _ip6gw="" ;;
				esac
			fi
		else
			case "$_proto" in
				dhcp|dhcpv6|pppoe) _ip=""; _mask=""; _gw=""; _bcast="" ;;
			esac
		fi
		if [ -n "$_rt_line" ]; then
			IFS=$_sep read -r _rt_n _rt_up _stat_ip _stat_mask _stat_gw _stat_bcast _stat_ip6 _stat_ip6gw _stat_uptime _stat_err _stat_l3dev _stat_proto <<EOF
$_rt_line
EOF
			if [ -z "$_ubus_dump" ] && [ -n "$_stat_proto" ] && [ -n "$_proto" ] && [ "$_proto" != "none" ] && [ "$_stat_proto" != "$_proto" ]; then
				_rt_up=""; _stat_ip=""; _stat_mask=""; _stat_gw=""; _stat_bcast=""; _stat_ip6=""; _stat_ip6gw=""; _stat_uptime=""; _stat_err=""; _stat_l3dev=""
			fi
			[ -n "$_rt_up" ] && _is_up="$_rt_up"
			[ -n "$_stat_err" ] && _err_code="$_stat_err"
			if [ -z "$_dev" ] && [ -n "$_stat_l3dev" ] && valid_ifname "$_stat_l3dev"; then
				if [ "$_proto" != "pptp" ] && [ "$_proto" != "l2tp" ]; then
					_dev="$_stat_l3dev"
				elif [ "$_is_up" = "true" ] && [ -d "/sys/class/net/$_stat_l3dev" ]; then
					_dev="$_stat_l3dev"
				fi
			fi
			if [ -n "$_stat_ip" ]; then valid_ipv4 "$_stat_ip" && _ip="$_stat_ip"; fi
			if [ -n "$_stat_mask" ]; then _mask=$(cidr_to_netmask "$_stat_mask"); fi
			if [ -n "$_stat_gw" ]; then valid_ipv4 "$_stat_gw" && _gw="$_stat_gw"; fi
			if [ -n "$_stat_bcast" ]; then valid_ipv4 "$_stat_bcast" && _bcast="$_stat_bcast"; fi
			if [ -n "$_stat_ip6" ]; then valid_ipv6 "$_stat_ip6" && _ip6addr="$_stat_ip6"; fi
			if [ -n "$_stat_ip6gw" ]; then valid_ipv6 "$_stat_ip6gw" && _ip6gw="$_stat_ip6gw"; fi
			# Interface DNS is only network.<iface>.dns. DNS learned from the
			# provider (ifstatus dns-server) is not the interface's setting.
			[ -n "$_stat_uptime" ] && _uptime="$_stat_uptime"
		fi
		if [ -z "$_dev" ] && { [ "$_proto" = "pptp" ] || [ "$_proto" = "l2tp" ]; } && [ "$_is_up" = "true" ] && [ -d "/sys/class/net/${_proto}-${_name}" ]; then
			_dev="${_proto}-${_name}"
		fi

		_sys_dev="${_dev:-$_name}"
		if [ -n "$_stat_l3dev" ] && valid_ifname "$_stat_l3dev" && [ -d "/sys/class/net/$_stat_l3dev" ]; then
			_sys_dev="$_stat_l3dev"
		fi
		if [ -n "$_sys_dev" ] && [ -d "/sys/class/net/$_sys_dev" ]; then
			_opstate=$(cat "/sys/class/net/$_sys_dev/operstate" 2>/dev/null)
			if [ "$_opstate" = "down" ]; then
				_is_up="false"
			fi
		fi

		valid_ipv4 "$_ip" || _ip=""
		valid_ipv4 "$_mask" || _mask=""
		valid_ipv4 "$_gw" || _gw=""
		valid_ipv4 "$_bcast" || _bcast=""

		_ip6_clean="${_ip6addr%%/*}"
		valid_ipv6 "$_ip6_clean" || _ip6addr=""

		valid_ipv6 "$_ip6gw" || _ip6gw=""

		_ip6p_clean="${_ip6prefix%%/*}"
		valid_ipv6 "$_ip6p_clean" || _ip6prefix=""

		if [ -z "$_gw" ] && [ "$_is_up" = "true" ] && [ -n "$_def_dev" ] && { [ "$_name" = "$_def_dev" ] || { [ -n "$_ip" ] && [ "$_dev" = "$_def_dev" ]; }; }; then
			valid_ipv4 "$_rt_gw" && _gw="$_rt_gw"
		fi

		_is_vpn="false"
		case "$_proto" in
			amneziawg|wireguard|openvpn|pptp|l2tp|AMNEZIAWG|WIREGUARD|OPENVPN|PPTP|L2TP) _is_vpn="true" ;;
		esac
		case "$_zone" in
			vpn|VPN) _is_vpn="true" ;;
		esac
		case " $_tuns " in *" $_name "*) _is_vpn="true" ;; esac
		_vpn_dev="$_name"
		if [ -n "$_dev" ] && [ "$_dev" != "$_name" ]; then
			case " $_tuns " in *" $_dev "*) _is_vpn="true"; _vpn_dev="$_dev" ;; esac
		fi
		_vpn_type=""
		[ "$_is_vpn" = "true" ] && _vpn_type=$(vpn_type "$_vpn_dev")

		_vpn_check_dev="$_vpn_dev"
		if [ "$_is_vpn" = "true" ] && [ ! -d "/sys/class/net/$_vpn_check_dev" ]; then
			if [ -n "$_stat_l3dev" ] && [ -d "/sys/class/net/$_stat_l3dev" ]; then
				_vpn_check_dev="$_stat_l3dev"
			elif [ -n "$_dev" ] && [ -d "/sys/class/net/$_dev" ]; then
				_vpn_check_dev="$_dev"
			fi
		fi
		if [ "$_is_vpn" = "true" ] && [ ! -d "/sys/class/net/$_vpn_check_dev" ]; then
			_is_up="false"
		fi
		if [ "$_is_up" = "false" ] && [ -z "$_err_code" ]; then
			case "$_proto" in
				pptp|pppoe|l2tp)
					if [ "$_log_loaded" = 0 ]; then
						_log_tail=$(logread -l 100 2>/dev/null || true)
						_log_loaded=1
					fi
					if [ -n "$_log_tail" ]; then
						_err_code=$(printf '%s\n' "$_log_tail" | awk -v ifn="$_name" -v pr="$_proto" -v has_gre="$_fw_any_gre" '
							/pppd|pptp|pppoe|l2tp|xl2tpd/ {
								low = tolower($0)
								if (index(low, "authentication failed") > 0 || index(low, "chap authentication failed") > 0 || index(low, "pap authentication failed") > 0) code = "AUTH_FAILED"
								else if (index(low, "mppe") > 0 && (index(low, "required") > 0 || index(low, "refused") > 0 || index(low, "fail") > 0 || index(low, "error") > 0)) code = "MPPE_FAILED"
								else if (index(low, "ccp terminated") > 0) code = "MPPE_FAILED"
								else if (index(low, "could not open control connection") > 0 || index(low, "connection refused") > 0) code = "CONNECT_REFUSED"
								else if (index(low, "no response to lcp") > 0 || index(low, "lcp: timeout") > 0 || index(low, "timed out") > 0) {
									code = (pr == "pptp" && has_gre != "1") ? "GRE_BLOCKED" : "CONNECT_TIMEOUT"
								}
							}
							END { print code }
						')
					fi
					;;
			esac
		fi

		_rx_bytes="null"
		_tx_bytes="null"
		if [ -n "$_sys_dev" ] && [ -d "/sys/class/net/$_sys_dev/statistics" ]; then
			_rx=$(cat "/sys/class/net/$_sys_dev/statistics/rx_bytes" 2>/dev/null)
			_tx=$(cat "/sys/class/net/$_sys_dev/statistics/tx_bytes" 2>/dev/null)
			case "$_rx" in ""|*[!0-9]*) ;; *) _rx_bytes="$_rx" ;; esac
			case "$_tx" in ""|*[!0-9]*) ;; *) _tx_bytes="$_tx" ;; esac
		fi

		_p_active="false"
		_p_def_gw="false"
		_p_sys_core="false"
		_p_can_down="true"
		_p_can_del="true"
		_p_reasons=""

		if [ -n "$_act_iface" ] && [ "$_name" = "$_act_iface" ]; then
			_p_active="true"
			_p_reasons="${_p_reasons:+$_p_reasons,}\"active_ssh_session\""
		fi

		if [ -n "$_def_dev" ] && { [ "$_name" = "$_def_dev" ] || [ "$_dev" = "$_def_dev" ]; }; then
			_p_def_gw="true"
			_p_reasons="${_p_reasons:+$_p_reasons,}\"default_gateway\""
		fi

		if [ "$_name" = "loopback" ] || [ "$_name" = "lo" ] || [ "$_name" = "lan" ] || [ "$_dev" = "br-lan" ]; then
			_p_sys_core="true"
			_p_reasons="${_p_reasons:+$_p_reasons,}\"system_core\""
		fi

		if [ "${_is_dhcp:-0}" -eq 1 ]; then
			_p_reasons="${_p_reasons:+$_p_reasons,}\"dhcp_server\""
		fi

		if [ "$_p_active" = "true" ] || [ "$_name" = "loopback" ] || [ "$_name" = "lo" ]; then
			_p_can_down="false"
		fi

		if [ "$_p_active" = "true" ] || [ "$_p_sys_core" = "true" ] || [ "$_p_def_gw" = "true" ] || [ "${_is_dhcp:-0}" -eq 1 ]; then
			_p_can_del="false"
		fi

		_dns_json="[]"
		if [ -n "$_dns_list" ]; then
			_dj=""
			for _d in $_dns_list; do
				if valid_ipv4 "$_d" || valid_ipv6 "$_d"; then
					_dj="${_dj:+$_dj,}\"$_d\""
				fi
			done
			[ -n "$_dj" ] && _dns_json="[$_dj]"
		fi

		_jesc() {
			case "$1" in
				*\"*|*\\*) printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' ;;
				*) printf '%s' "$1" ;;
			esac
		}
		_name_esc=$(_jesc "$_name")
		_proto_esc=$(_jesc "$_proto")
		[ -n "$_dev" ] && _dev_json="\"$(_jesc "$_dev")\"" || _dev_json="null"
		[ -n "$_ip" ] && _ip_json="\"$_ip\"" || _ip_json="null"
		[ -n "$_uci_ip" ] && _uci_ip_json="\"$_uci_ip\"" || _uci_ip_json="null"
		[ -n "$_mask" ] && _mask_json="\"$_mask\"" || _mask_json="null"
		[ -n "$_gw" ] && _gw_json="\"$_gw\"" || _gw_json="null"
		[ -n "$_bcast" ] && _bcast_json="\"$_bcast\"" || _bcast_json="null"
		[ -n "$_zone" ] && _zone_json="\"$(_jesc "$_zone")\"" || _zone_json="null"
		[ -n "$_reqprefix" ] && _reqprefix_json="\"$(_jesc "$_reqprefix")\"" || _reqprefix_json="null"
		[ -n "$_ip6addr" ] && _ip6addr_json="\"$_ip6addr\"" || _ip6addr_json="null"
		[ -n "$_ip6gw" ] && _ip6gw_json="\"$_ip6gw\"" || _ip6gw_json="null"
		[ -n "$_ip6prefix" ] && _ip6prefix_json="\"$_ip6prefix\"" || _ip6prefix_json="null"
		[ -n "$_err_code" ] && _err_json="\"$(_jesc "$_err_code")\"" || _err_json="null"
		[ -n "$_if_server" ] && _srv_json="\"$(_jesc "$_if_server")\"" || _srv_json="null"
		[ -n "$_if_user" ] && _usr_json="\"$(_jesc "$_if_user")\"" || _usr_json="null"
		[ -n "$_if_uplink" ] && _upl_json="\"$(_jesc "$_if_uplink")\"" || _upl_json="null"
		[ -n "$_if_pppd_opts" ] && _pppd_json="\"$(_jesc "$_if_pppd_opts")\"" || _pppd_json="null"
		[ "$_if_auto_gre" = "1" ] && _agre_json="true" || _agre_json="false"

		[ "$_first_iface" -eq 0 ] && printf ','
		_first_iface=0

		printf '{"name":"%s","device":%s,"isUp":%s,"proto":"%s","vpnType":"%s","ipAddress":%s,"uciIpAddress":%s,"netmask":%s,"gateway":%s,"broadcast":%s,"dnsServers":%s,"zone":%s,"isVPN":%s,"rxBytes":%s,"txBytes":%s,"uptime":%s,"reqprefix":%s,"ip6Address":%s,"ip6Gateway":%s,"ip6Prefix":%s,"error":%s,"server":%s,"username":%s,"uplink":%s,"pppdOptions":%s,"autoGre":%s,"protection":{"isActiveSession":%s,"isDefaultGateway":%s,"isSystemCore":%s,"canDown":%s,"canDelete":%s,"reasons":[%s]}}' \
			"$_name_esc" "$_dev_json" "$_is_up" "$_proto_esc" "$_vpn_type" "$_ip_json" "$_uci_ip_json" "$_mask_json" "$_gw_json" "$_bcast_json" "$_dns_json" "$_zone_json" "$_is_vpn" "$_rx_bytes" "$_tx_bytes" "$_uptime" "$_reqprefix_json" "$_ip6addr_json" "$_ip6gw_json" "$_ip6prefix_json" "$_err_json" "$_srv_json" "$_usr_json" "$_upl_json" "$_pppd_json" "$_agre_json" \
			"$_p_active" "$_p_def_gw" "$_p_sys_core" "$_p_can_down" "$_p_can_del" "$_p_reasons"
	done < "$_meta_tmp"
	rm -f "$_meta_tmp" "$_rt_tmp" 2>/dev/null
	printf ']\n'
	;;

iface-up)
	_name="$1"
	if [ -z "$_name" ] || ! valid_ifname "$_name"; then
		echo "bad interface name" >&2
		exit 1
	fi
	if [ "$(vpn_type "$_name")" = xray ]; then
		/etc/init.d/xray start >/dev/null 2>&1 || { echo "xray start failed" >&2; exit 1; }
	fi
	ifup "$_name" || { echo "ifup failed" >&2; exit 1; }
	echo "ok"
	;;

iface-down)
	_name="$1"
	if [ -z "$_name" ] || ! valid_ifname "$_name"; then
		echo "bad interface name" >&2
		exit 1
	fi
	_act=$(active_logical_interface)
	if [ -n "$_act" ] && [ "$_name" = "$_act" ]; then
		echo "error: cannot disable active connection interface ($_name)" >&2
		exit 2
	fi
	if [ "$_name" = "loopback" ]; then
		echo "error: cannot disable system interface ($_name)" >&2
		exit 2
	fi
	if [ "$(vpn_type "$_name")" = xray ]; then
		/etc/init.d/xray stop >/dev/null 2>&1 || { echo "xray stop failed" >&2; exit 1; }
	fi
	ifdown "$_name" || { echo "ifdown failed" >&2; exit 1; }
	echo "ok"
	;;

iface-delete)
	_name="$1"
	if [ -z "$_name" ] || ! valid_ifname "$_name"; then
		echo "bad interface name" >&2
		exit 1
	fi
	_act=$(active_logical_interface)
	if [ -n "$_act" ] && [ "$_name" = "$_act" ]; then
		echo "error: cannot delete active connection interface ($_name)" >&2
		exit 2
	fi
	if [ "$_name" = "loopback" ] || [ "$_name" = "lan" ]; then
		echo "error: cannot delete system interface ($_name)" >&2
		exit 2
	fi
	_old_dev=$(uci -q get "network.$_name.device" 2>/dev/null)
	[ -n "$_old_dev" ] || _old_dev=$(uci -q get "network.$_name.ifname" 2>/dev/null)
	_old_proto=$(uci -q get "network.$_name.proto" 2>/dev/null)
	_old_srv=$(uci -q get "network.$_name.server" 2>/dev/null)
	_old_uplink_target=$(uci -q get "network.pilot_uplink_${_name}.target" 2>/dev/null)
	_is_xray_del=0
	if [ "$_old_proto" = "xray" ]; then
		_is_xray_del=1
	elif [ -n "$_old_dev" ]; then
		for _xd in $(xray_tun_names); do
			[ "$_xd" = "$_old_dev" ] && _is_xray_del=1
		done
		case "$_old_dev" in xray*) [ -x /etc/init.d/xray ] && _is_xray_del=1 ;; esac
	fi
	uci -q delete "network.$_name"
	uci -q delete "network.${_name}_peer"
	uci -q delete "network.${_name}_rt"
	uci -q delete "network.${_name}_rule"
	if [ "$_is_xray_del" = 1 ]; then
		/etc/init.d/xray stop >/dev/null 2>&1 || true
		/etc/init.d/xray disable >/dev/null 2>&1 || true
		rm -f /etc/xray/config.json /etc/xray/sub.json /etc/xray/sub.url /etc/xray/sub.ua 2>/dev/null || true
		rm -f "/tmp/pilot-xray-ok.$_name" "/tmp/pilot-xray-rx.$_name" 2>/dev/null || true
		if [ -n "$_old_dev" ]; then
			rm -f "/tmp/pilot-xray-ok.$_old_dev" "/tmp/pilot-xray-rx.$_old_dev" 2>/dev/null || true
		fi
	fi
	_id_noglob=0
	case "$-" in *f*) _id_noglob=1 ;; esac
	set -f
	_uci_net_del=$(uci -q show network 2>/dev/null | tr -d "'")
	_old_dev_shared=0
	if [ -n "$_old_dev" ]; then
		for _odl in $(printf '%s\n' "$_uci_net_del" | awk -F'[.=]' -v target="$_name" -v dev="$_old_dev" '
			($3 == "device" || $3 == "ifname") && $2 != target && $4 == dev { print $2 }
		'); do
			_old_dev_shared=1
			break
		done
	fi
	# Delete any named or anonymous peer sections for this vpn (amneziawg_<name>, wireguard_<name>).
	for _psec in $(printf '%s\n' "$_uci_net_del" | awk -F'[.=]' -v target="$_name" '
		NF == 3 && substr($2, 1, 1) != "@" && ($3 == ("amneziawg_" target) || $3 == ("wireguard_" target)) { print $2 }
	'); do
		uci -q delete "network.$_psec"
	done
	_del_guard=0
	while [ "$_del_guard" -lt 64 ] && uci -q get "network.@amneziawg_${_name}[0]" >/dev/null 2>&1; do
		uci -q delete "network.@amneziawg_${_name}[0]" >/dev/null 2>&1 || break
		_del_guard=$((_del_guard + 1))
	done
	_del_guard=0
	while [ "$_del_guard" -lt 64 ] && uci -q get "network.@wireguard_${_name}[0]" >/dev/null 2>&1; do
		uci -q delete "network.@wireguard_${_name}[0]" >/dev/null 2>&1 || break
		_del_guard=$((_del_guard + 1))
	done
	_zi=0
	while :; do
		_zname=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null)
		[ -z "$_zname" ] && break
		_nets=$(uci -q get "firewall.@zone[$_zi].network" 2>/dev/null)
		case " $_nets " in
			*" $_name "*)
				_nnets=""
				for _n in $_nets; do
					[ "$_n" != "$_name" ] && _nnets="${_nnets:+$_nnets }$_n"
				done
				uci -q set "firewall.@zone[$_zi].network=$_nnets"
				;;
		esac
		_zdevs=$(uci -q get "firewall.@zone[$_zi].device" 2>/dev/null)
		if [ -n "$_zdevs" ]; then
			_nzdevs=""
			_zd_changed=0
			for _zd in $_zdevs; do
				if [ "$_zd" = "$_name" ] || { [ -n "$_old_dev" ] && [ "$_old_dev_shared" = 0 ] && [ "$_zd" = "$_old_dev" ]; }; then
					_zd_changed=1
				else
					_nzdevs="${_nzdevs:+$_nzdevs }$_zd"
				fi
			done
			if [ "$_zd_changed" = 1 ]; then
				if [ -n "$_nzdevs" ]; then
					uci -q set "firewall.@zone[$_zi].device=$_nzdevs"
				else
					uci -q delete "firewall.@zone[$_zi].device"
				fi
			fi
		fi
		_zi=$((_zi + 1))
	done
	[ "$_id_noglob" = 0 ] && set +f
	uci -q delete "firewall.pilot_gre_${_name}" 2>/dev/null || true
	uci -q delete "network.pilot_uplink_${_name}" 2>/dev/null || true
	uci -q delete "network.pilot_uplink_rule_${_name}" 2>/dev/null || true
	if [ -n "$_old_uplink_target" ]; then
		ip -4 route del "$_old_uplink_target" 2>/dev/null || true
		ip -4 route del "$_old_uplink_target" table 201 2>/dev/null || true
	elif [ -n "$_old_srv" ] && valid_ipv4 "$_old_srv"; then
		ip -4 route del "${_old_srv}/32" 2>/dev/null || true
		ip -4 route del "${_old_srv}/32" table 201 2>/dev/null || true
	fi
	rm -f /tmp/pilot-tuns.cache "$IFACE_FILE" 2>/dev/null || true
	uci commit network >/dev/null 2>&1 || true
	uci commit firewall >/dev/null 2>&1 || true
	trigger_config_change network || { echo "network reload failed" >&2; exit 1; }
	trigger_config_change firewall || { echo "fw4 reload failed" >&2; exit 1; }
	echo "ok"
	;;

iface-create-options)
	_ic_noglob=0
	case "$-" in *f*) _ic_noglob=1 ;; esac
	set -f

	_protos="static none"
	if [ -x /usr/bin/xray ] || [ -x /etc/init.d/xray ] || command -v xray >/dev/null 2>&1; then
		_protos="$_protos xray"
	fi
	_pdir="${PILOT_NETIFD_PROTO_DIR:-/lib/netifd/proto}"
	if [ -d "$_pdir" ]; then
		set +f
		for _pf in "$_pdir"/*.sh; do
			[ -e "$_pf" ] || continue
			_pn=$(basename "$_pf" .sh)
			[ "$_pn" = "ppp" ] && continue
			valid_ifname "$_pn" || continue
			case " $_protos " in *" $_pn "*) ;; *) _protos="${_protos:+$_protos }$_pn" ;; esac
		done
		if [ -e "$_pdir/ppp.sh" ]; then
			_pppd_dir="${PILOT_PPPD_PLUGIN_DIR:-/usr/lib/pppd}"
			_has_pppoe=0
			_has_pptp=0
			if [ -d "$_pppd_dir" ]; then
				for _so in "$_pppd_dir"/*/pppoe.so "$_pppd_dir"/pppoe.so; do
					[ -e "$_so" ] && _has_pppoe=1 && break
				done
				for _so in "$_pppd_dir"/*/pptp.so "$_pppd_dir"/pptp.so; do
					[ -e "$_so" ] && _has_pptp=1 && break
				done
			fi
			if [ "$_has_pppoe" = 1 ]; then
				case " $_protos " in *" pppoe "*) ;; *) _protos="${_protos:+$_protos }pppoe" ;; esac
			fi
			if [ "$_has_pptp" = 1 ]; then
				case " $_protos " in *" pptp "*) ;; *) _protos="${_protos:+$_protos }pptp" ;; esac
			fi
		fi
		set -f
	fi

	_uci_show=$(uci -q show network 2>/dev/null | tr -d "'")
	_uci_ifaces=""
	_dev_map=""
	for _ul in $(printf '%s\n' "$_uci_show" | grep '=interface$'); do
		_ifn=${_ul#network.}
		_ifn=${_ifn%%=*}
		valid_ifname "$_ifn" || continue
		[ "$_ifn" = "loopback" ] && continue
		[ "$_ifn" = "globals" ] && continue
		case " $_uci_ifaces " in *" $_ifn "*) ;; *) _uci_ifaces="${_uci_ifaces:+$_uci_ifaces }$_ifn" ;; esac
		_dev=$(uci -q get "network.$_ifn.device" 2>/dev/null)
		[ -z "$_dev" ] && _dev=$(uci -q get "network.$_ifn.ifname" 2>/dev/null)
		for _d1 in $_dev; do
			_dev_map="${_dev_map}${_d1}|${_ifn}
"
		done
	done

	_zones=""
	_zi=0
	while :; do
		_zn=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null)
		[ -z "$_zn" ] && break
		if printf '%s\n' "$_zn" | grep -qE '^[A-Za-z0-9_.-]{1,16}$'; then
			case " $_zones " in *" $_zn "*) ;; *) _zones="${_zones:+$_zones }$_zn" ;; esac
		fi
		_zi=$((_zi + 1))
	done

	_sys_devs=""
	if [ -d /sys/class/net ]; then
		set +f
		for _sp in /sys/class/net/*; do
			[ -e "$_sp" ] || continue
			_dn=$(basename "$_sp")
			[ "$_dn" = "lo" ] && continue
			printf '%s\n' "$_dn" | grep -qE '^[A-Za-z0-9_.@-]{1,32}$' || continue
			case "$_dn" in
				br-*) _dk="bridge" ;;
				phy*-*|wlan*) _dk="wireless" ;;
				awg*|wg*|xray*|tun*|tap*) _dk="vpn" ;;
				*.*) _dk="vlan" ;;
				eth*|lan*|wan*) _dk="ethernet" ;;
				*)
					if [ -d "$_sp/wireless" ] || [ -d "$_sp/phy80211" ]; then
						_dk="wireless"
					elif [ -e "$_sp/device" ]; then
						_dk="ethernet"
					else
						_dk="other"
					fi
					;;
			esac
			_sys_devs="${_sys_devs}${_dn}|${_dk}
"
		done
		set -f
	fi

	# Map Wi-Fi AP SSIDs and UCI network memberships cleanly without failing when iw/wireless is absent.
	_wifi_meta=""
	if printf '%s\n' "$_sys_devs" | grep -q '|wireless$'; then
		_wifi_meta=$(uci -q show wireless 2>/dev/null | awk '
			function clean(s) {
				sub(/^[ \t]*'\''/, "", s); sub(/'\''[ \t]*$/, "", s)
				return s
			}
			/^wireless\.[^.=]+='\''?wifi-iface'\''?$/ {
				s = $0; sub(/^wireless\./, "", s); sub(/=.*/, "", s)
				secs[s] = 1
				next
			}
			/^wireless\.[^.=]+\.[^.=]+=/ {
				line = $0
				eq = index(line, "=")
				key = substr(line, 1, eq - 1)
				val = clean(substr(line, eq + 1))
				sub(/^wireless\./, "", key)
				dot = index(key, ".")
				if (dot <= 1) next
				s = substr(key, 1, dot - 1)
				opt = substr(key, dot + 1)
				if (!(s in secs)) next
				if (opt == "ifname") w_if[s] = val
				else if (opt == "device") w_dev[s] = val
				else if (opt == "network") w_net[s] = val
				else if (opt == "ssid") w_ssid[s] = val
				else if (opt == "mode") w_mode[s] = val
				else if (opt == "disabled") w_dis[s] = val
			}
			END {
				for (s in secs) {
					if (w_dis[s] == "1") continue
					if (w_mode[s] != "" && w_mode[s] != "ap") continue
					printf "%s|%s|%s|%s\n", w_if[s], w_dev[s], w_net[s], w_ssid[s]
				}
			}
		')
	fi

	printf '{"protocols":['
	_first=1
	for _pr in $_protos; do
		[ "$_first" = 1 ] && _first=0 || printf ','
		printf '"%s"' "$_pr"
	done
	printf '],"devices":['
	_first=1
	_saved_ifs=$IFS
	IFS='
'
	for _sd in $_sys_devs; do
		[ -z "$_sd" ] && continue
		_dn=${_sd%%|*}
		_dk=${_sd#*|}
		_used_list=""
		_add_used() {
			case " $_used_list " in *" $1 "*) ;; *) _used_list="${_used_list:+$_used_list }$1" ;; esac
		}
		for _dm in $_dev_map; do
			[ -z "$_dm" ] && continue
			_dkey=${_dm%%|*}
			_dif=${_dm#*|}
			[ "$_dkey" = "$_dn" ] && _add_used "$_dif"
		done
		_wlabel=""
		if [ "$_dk" = "wireless" ]; then
			_wlabel=$(iw dev "$_dn" info 2>/dev/null | awk '$1=="ssid" { sub(/^[ \t]*ssid[ \t]+/, ""); print; exit }')
			for _wm in $_wifi_meta; do
				[ -z "$_wm" ] && continue
				_wm_if=${_wm%%|*}; _wm_rest=${_wm#*|}
				_wm_dev=${_wm_rest%%|*}; _wm_rest=${_wm_rest#*|}
				_wm_net=${_wm_rest%%|*}; _wm_ssid=${_wm_rest#*|}
				_wm_match=0
				if [ -n "$_wm_if" ] && [ "$_wm_if" = "$_dn" ]; then
					_wm_match=1
				elif [ -n "$_wlabel" ] && [ -n "$_wm_ssid" ] && [ "$_wm_ssid" = "$_wlabel" ]; then
					_wm_match=1
				elif [ -z "$_wm_if" ] && [ -n "$_wm_dev" ]; then
					case "$_wm_dev:$_dn" in
						radio0:phy0-ap*|radio1:phy1-ap*|radio2:phy2-ap*)
							[ -z "$_wlabel" ] && _wm_match=1
							;;
					esac
				fi
				if [ "$_wm_match" = 1 ]; then
					[ -z "$_wlabel" ] && [ -n "$_wm_ssid" ] && _wlabel=$_wm_ssid
					[ -n "$_wm_net" ] && _add_used "$_wm_net"
				fi
			done
			if [ -z "$_used_list" ]; then
				for _dm in $_dev_map; do
					[ -z "$_dm" ] && continue
					_dkey=${_dm%%|*}
					_dif=${_dm#*|}
					case "$_dkey" in br-*)
						[ -e "/sys/class/net/$_dkey/brif/$_dn" ] && _add_used "$_dif"
						;;
					esac
				done
			fi
		fi
		[ "$_first" = 1 ] && _first=0 || printf ','
		printf '{"name":"%s","kind":"%s","usedBy":[' "$_dn" "$_dk"
		_uf=1
		IFS=$_saved_ifs
		for _dif in $_used_list; do
			[ -z "$_dif" ] && continue
			[ "$_uf" = 1 ] && _uf=0 || printf ','
			printf '"%s"' "$_dif"
		done
		IFS='
'
		printf ']'
		if [ -n "$_wlabel" ]; then
			_wlabel_esc=$(printf '%s' "$_wlabel" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')
			[ -n "$_wlabel_esc" ] && printf ',"label":"%s"' "$_wlabel_esc"
		fi
		printf '}'
	done
	IFS=$_saved_ifs
	for _ifn in $_uci_ifaces; do
		[ "$_first" = 1 ] && _first=0 || printf ','
		printf '{"name":"@%s","kind":"alias","usedBy":["%s"]}' "$_ifn" "$_ifn"
	done
	printf '],"zones":['
	_first=1
	for _zn in $_zones; do
		[ "$_first" = 1 ] && _first=0 || printf ','
		printf '"%s"' "$_zn"
	done
	printf ']}\n'

	[ "$_ic_noglob" = 0 ] && set +f
	;;

iface-set)
	_name="$1"
	if [ -z "$_name" ] || ! valid_ifname "$_name"; then
		echo "bad interface name" >&2
		exit 1
	fi
	_create=0
	_proto_val=""
	_device_val=""
	_server_val=""
	_username_val=""
	_password_val=""
	_uplink_val=""
	_has_uplink=0
	_auto_gre_val=""
	_req_zone=""

	_pairs=""
	while IFS= read -r _line || [ -n "$_line" ]; do
		_line=$(printf '%s' "$_line" | tr -d '\r')
		[ -z "$_line" ] && continue
		case "$_line" in
			*=*) ;;
			*) echo "bad input" >&2; exit 1 ;;
		esac
		_k="${_line%%=*}"
		_v="${_line#*=}"

		case "$_k" in
			proto|device|ipaddr|netmask|gateway|broadcast|metric|mtu|enabled|dns|username|password|pppd_options|server|uplink|auto_gre|macaddr|zone|mssfix|reqprefix|ip6addr|ip6Address|ip6gw|ip6Gateway|ip6prefix|ip6Prefix|create) ;;
			*) echo "bad key: $_k" >&2; exit 1 ;;
		esac

		if [ "$_k" = "create" ]; then
			case "$_v" in
				1) _create=1 ;;
				*) echo "bad create: $_v" >&2; exit 1 ;;
			esac
			continue
		fi

		case "$_k" in
			ip6Address) _k="ip6addr" ;;
			ip6Gateway) _k="ip6gw" ;;
			ip6Prefix) _k="ip6prefix" ;;
		esac

		case "$_k" in
			proto)
				case "$_v" in
					dhcp|dhcpv6|static|pppoe|none|amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray) ;;
					*)
						_cur_proto=$(uci -q get "network.$_name.proto" 2>/dev/null)
						if [ "$_v" != "$_cur_proto" ]; then
							echo "bad proto: $_v" >&2; exit 1
						fi
						;;
				esac
				_proto_val="$_v"
				;;
			device)
				if [ -n "$_v" ]; then
					case "$_v" in
						-*) echo "bad device: $_v" >&2; exit 1 ;;
					esac
					printf '%s\n' "$_v" | grep -qE '^[A-Za-z0-9_.@-]{1,32}$' || { echo "bad device: $_v" >&2; exit 1; }
				fi
				_device_val="$_v"
				;;
			ipaddr)
				if [ -n "$_v" ]; then
					_ip_clean="${_v%%/*}"
					valid_ipv4 "$_ip_clean" || { echo "bad ipaddr: $_v" >&2; exit 1; }
					if [ "$_v" != "$_ip_clean" ]; then
						_mask_clean="${_v#*/}"
						if ! valid_ipv4 "$_mask_clean"; then
							case "$_mask_clean" in ""|*[!0-9]*) echo "bad ipaddr mask: $_v" >&2; exit 1 ;; esac
							if [ "$_mask_clean" -lt 1 ] 2>/dev/null || [ "$_mask_clean" -gt 32 ] 2>/dev/null; then
								echo "bad ipaddr mask: $_v" >&2; exit 1
							fi
						fi
					fi
				fi
				;;
			netmask)
				if [ -n "$_v" ]; then
					valid_ipv4 "$_v" || { echo "bad netmask: $_v" >&2; exit 1; }
				fi
				;;
			gateway)
				if [ -n "$_v" ]; then
					valid_ipv4 "$_v" || { echo "bad gateway: $_v" >&2; exit 1; }
				fi
				;;
			broadcast)
				if [ -n "$_v" ]; then
					valid_ipv4 "$_v" || { echo "bad broadcast: $_v" >&2; exit 1; }
				fi
				;;
			ip6addr)
				if [ -n "$_v" ]; then
					_ip6_clean="${_v%%/*}"
					valid_ipv6 "$_ip6_clean" || { echo "bad ip6addr: $_v" >&2; exit 1; }
					if [ "$_v" != "$_ip6_clean" ]; then
						_p_clean="${_v#*/}"
						case "$_p_clean" in ""|*[!0-9]*) echo "bad ip6addr prefix: $_v" >&2; exit 1 ;; esac
						if [ "$_p_clean" -lt 1 ] 2>/dev/null || [ "$_p_clean" -gt 128 ] 2>/dev/null; then
							echo "bad ip6addr prefix: $_v" >&2; exit 1
						fi
					fi
				fi
				;;
			ip6gw)
				if [ -n "$_v" ]; then
					valid_ipv6 "$_v" || { echo "bad ip6gw: $_v" >&2; exit 1; }
				fi
				;;
			ip6prefix)
				if [ -n "$_v" ]; then
					_ip6p_clean="${_v%%/*}"
					valid_ipv6 "$_ip6p_clean" || { echo "bad ip6prefix: $_v" >&2; exit 1; }
					if [ "$_v" != "$_ip6p_clean" ]; then
						_p_clean="${_v#*/}"
						case "$_p_clean" in ""|*[!0-9]*) echo "bad ip6prefix prefix: $_v" >&2; exit 1 ;; esac
						if [ "$_p_clean" -lt 1 ] 2>/dev/null || [ "$_p_clean" -gt 128 ] 2>/dev/null; then
							echo "bad ip6prefix prefix: $_v" >&2; exit 1
						fi
					fi
				fi
				;;
			metric)
				if [ -n "$_v" ]; then
					case "$_v" in *[!0-9]*) echo "bad metric: $_v" >&2; exit 1 ;; esac
					if [ "$_v" -lt 0 ] 2>/dev/null || [ "$_v" -gt 65535 ] 2>/dev/null; then
						echo "bad metric: $_v" >&2; exit 1
					fi
				fi
				;;
			mtu)
				if [ -n "$_v" ]; then
					case "$_v" in *[!0-9]*) echo "bad mtu: $_v" >&2; exit 1 ;; esac
					if [ "$_v" -lt 576 ] 2>/dev/null || [ "$_v" -gt 9200 ] 2>/dev/null; then
						echo "bad mtu: $_v" >&2; exit 1
					fi
				fi
				;;
			enabled)
				case "$_v" in
					0|1) ;;
					*) echo "bad enabled: $_v" >&2; exit 1 ;;
				esac
				;;
			mssfix)
				case "$_v" in
					0|1) ;;
					*) echo "bad mssfix: $_v" >&2; exit 1 ;;
				esac
				;;
			username)
				if [ -n "$_v" ]; then
					printf '%s\n' "$_v" | grep -qE '^[a-zA-Z0-9_.@-]{1,64}$' || { echo "bad username" >&2; exit 1; }
				fi
				_username_val="$_v"
				;;
			server)
				if [ -n "$_v" ]; then
					case "$_v" in
						-*) echo "bad server: $_v" >&2; exit 1 ;;
					esac
					if ! valid_ipv4 "$_v" && ! valid_ipv6 "$_v"; then
						printf '%s\n' "$_v" | grep -qE '^[A-Za-z0-9][A-Za-z0-9.-]{0,127}$' || { echo "bad server: $_v" >&2; exit 1; }
						case "$_v" in
							*.|*..* ) echo "bad server: $_v" >&2; exit 1 ;;
						esac
					fi
				fi
				_server_val="$_v"
				;;
			password)
				_cr=$(printf '\r')
				_lf='
'
				case "$_v" in
					*"$_cr"*|*"$_lf"*) echo "bad password" >&2; exit 1 ;;
				esac
				_password_val="$_v"
				;;
			uplink)
				if [ -n "$_v" ]; then
					valid_ifname "$_v" || { echo "bad uplink: $_v" >&2; exit 1; }
				fi
				_uplink_val="$_v"
				_has_uplink=1
				;;
			auto_gre)
				case "$_v" in
					0|1) _auto_gre_val="$_v" ;;
					*) echo "bad auto_gre: $_v" >&2; exit 1 ;;
				esac
				;;
			macaddr)
				if [ -n "$_v" ]; then
					valid_mac "$_v" || { echo "bad mac: $_v" >&2; exit 1; }
				fi
				;;
			zone)
				printf '%s\n' "$_v" | grep -qE '^[a-zA-Z0-9_]{1,16}$' || { echo "bad zone" >&2; exit 1; }
				_req_zone="$_v"
				;;
			reqprefix)
				if [ -n "$_v" ]; then
					case "$_v" in
						auto|no) ;;
						*)
							case "$_v" in ""|*[!0-9]*) echo "bad reqprefix: $_v" >&2; exit 1 ;; esac
							if [ "$_v" -lt 1 ] 2>/dev/null || [ "$_v" -gt 64 ] 2>/dev/null; then
								echo "bad reqprefix: $_v" >&2; exit 1
							fi
							;;
					esac
				fi
				;;
			dns)
				if [ -n "$_v" ]; then
					for _dip in $_v; do
						if ! valid_ipv4 "$_dip" && ! valid_ipv6 "$_dip"; then
							echo "invalid dns" >&2; exit 1
						fi
					done
				fi
				;;
		esac

		_pairs="${_pairs}${_k}=${_v}
"
	done

	if [ -n "$_req_zone" ] && [ -n "$(uci -q get "firewall.@zone[0].name" 2>/dev/null)" ]; then
		_zi=0
		_req_zone_found=0
		while _zn=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null) && [ -n "$_zn" ] && [ "$_zi" -lt 64 ]; do
			if [ "$_zn" = "$_req_zone" ]; then
				_req_zone_found=1
				break
			fi
			_zi=$((_zi + 1))
		done
		if [ "$_req_zone_found" != 1 ]; then
			echo "firewall zone $_req_zone not found" >&2
			exit 1
		fi
	fi

	if [ "$_create" = 1 ]; then
		case "$_name" in
			loopback|globals) echo "reserved interface name" >&2; exit 1 ;;
		esac
		if uci -q get "network.$_name" >/dev/null 2>&1; then
			echo "interface exists" >&2
			exit 1
		fi
		case "$_pairs" in
			*proto=*) ;;
			*) echo "proto required" >&2; exit 1 ;;
		esac
		case "$_proto_val" in
			amneziawg|wireguard)
				if [ -n "$_device_val" ]; then
					echo "vpn protocol uses its own virtual device" >&2
					exit 1
				fi
				;;
			pptp|l2tp)
				if [ -n "$_device_val" ]; then
					echo "vpn protocol uses its own virtual device" >&2
					exit 1
				fi
				if [ -z "$_server_val" ]; then
					echo "$_proto_val requires server" >&2
					exit 1
				fi
				if [ -z "$_username_val" ]; then
					echo "$_proto_val requires username" >&2
					exit 1
				fi
				if [ -z "$_password_val" ]; then
					echo "$_proto_val requires password" >&2
					exit 1
				fi
				;;
			pppoe)
				case "$_device_val" in
					""|@*|lo|awg*|wg*|tun*|tap*)
						echo "pppoe requires a non-vpn L2 device" >&2
						exit 1
						;;
				esac
				;;
			dhcp|dhcpv6|static)
				case "$_device_val" in
					lo|awg*|wg*|tun*|tap*)
						echo "invalid device for protocol" >&2
						exit 1
						;;
				esac
				;;
			none)
				case "$_device_val" in
					lo|@*)
						echo "invalid device for protocol" >&2
						exit 1
						;;
				esac
				;;
		esac
		uci -q set "network.$_name=interface"
		case "$_proto_val" in
			amneziawg|wireguard)
				uci -q set "network.$_name.defaultroute=0"
				;;
		esac
	else
		uci -q get "network.$_name" >/dev/null 2>&1 || uci -q set "network.$_name=interface"
	fi

	_zone_val=""
	_mssfix_val=""
	_old_proto_val=$(uci -q get "network.$_name.proto" 2>/dev/null || true)
	_old_uplink_val=$(uci -q get "network.$_name.interface" 2>/dev/null)
	[ -z "$_old_uplink_val" ] && _old_uplink_val=$(uci -q get "network.$_name.pilot_uplink" 2>/dev/null)
	_old_server_val=$(uci -q get "network.$_name.server" 2>/dev/null)
	_old_route_target=$(uci -q get "network.pilot_uplink_${_name}.target" 2>/dev/null)
	_seen_keys=""

	_saved_ifs=$IFS
	IFS='
'
	set -f
	for _p in $_pairs; do
		[ -z "$_p" ] && continue
		_k="${_p%%=*}"
		_v="${_p#*=}"
		_seen_keys="${_seen_keys:+$_seen_keys }$_k"
		case "$_k" in
			proto)
				uci -q set "network.$_name.proto=$_v"
				;;
			device)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.device=$_v"
				else
					uci -q delete "network.$_name.device"
				fi
				;;
			ipaddr)
				if [ -n "$_v" ]; then
					case "$_v" in
						*/*)
							_ip_clean="${_v%%/*}"
							_mask_clean="${_v#*/}"
							uci -q set "network.$_name.ipaddr=$_v"
							if ! valid_ipv4 "$_mask_clean"; then
								_calc_mask=$(cidr_to_netmask "$_mask_clean")
								[ -n "$_calc_mask" ] && uci -q set "network.$_name.netmask=$_calc_mask"
							else
								uci -q set "network.$_name.netmask=$_mask_clean"
							fi
							;;
						*)
							uci -q set "network.$_name.ipaddr=$_v"
							;;
					esac
				else
					uci -q delete "network.$_name.ipaddr"
				fi
				;;
			netmask)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.netmask=$_v"
				else
					uci -q delete "network.$_name.netmask"
				fi
				;;
			gateway)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.gateway=$_v"
				else
					uci -q delete "network.$_name.gateway"
				fi
				;;
			broadcast)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.broadcast=$_v"
				else
					uci -q delete "network.$_name.broadcast"
				fi
				;;
			ip6addr)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.ip6addr=$_v"
				else
					uci -q delete "network.$_name.ip6addr"
				fi
				;;
			ip6gw)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.ip6gw=$_v"
				else
					uci -q delete "network.$_name.ip6gw"
				fi
				;;
			ip6prefix)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.ip6prefix=$_v"
				else
					uci -q delete "network.$_name.ip6prefix"
				fi
				;;
			metric)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.metric=$_v"
				else
					uci -q delete "network.$_name.metric"
				fi
				;;
			mtu)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.mtu=$_v"
				else
					uci -q delete "network.$_name.mtu"
				fi
				;;
			enabled)
				if [ "$_v" = "1" ]; then
					uci -q delete "network.$_name.disabled"
					uci -q set "network.$_name.enabled=1"
				else
					uci -q set "network.$_name.disabled=1"
					uci -q set "network.$_name.enabled=0"
				fi
				;;
			username)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.username=$_v"
				else
					uci -q delete "network.$_name.username"
				fi
				;;
			server)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.server=$_v"
				else
					uci -q delete "network.$_name.server"
				fi
				;;
			password)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.password=$_v"
				else
					uci -q delete "network.$_name.password"
				fi
				;;
			pppd_options)
				if [ -n "$_v" ]; then
					if printf '%s\n' "$_v" | grep -qE '^[A-Za-z0-9_., -]{1,128}$'; then
						uci -q set "network.$_name.pppd_options=$_v"
					else
						echo "invalid pppd_options" >&2
						exit 1
					fi
				else
					uci -q delete "network.$_name.pppd_options"
				fi
				;;
			macaddr)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.macaddr=$_v"
				else
					uci -q delete "network.$_name.macaddr"
				fi
				;;
			dns)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.dns=$_v"
				else
					uci -q delete "network.$_name.dns"
				fi
				;;
			reqprefix)
				if [ -n "$_v" ]; then
					uci -q set "network.$_name.reqprefix=$_v"
				else
					uci -q delete "network.$_name.reqprefix"
				fi
				;;
			zone)
				_zone_val="$_v"
				;;
			mssfix)
				_mssfix_val="$_v"
				uci -q set "network.$_name.mssfix=$_v"
				;;
		esac
	done
	set +f
	IFS=$_saved_ifs

	if [ -n "$_zone_val" ]; then
		_zi=0
		while :; do
			_zname=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null)
			[ -z "$_zname" ] && break
			_nets=$(uci -q get "firewall.@zone[$_zi].network" 2>/dev/null)
			case " $_nets " in
				*" $_name "*)
					_nnets=""
					for _n in $_nets; do
						[ "$_n" != "$_name" ] && _nnets="${_nnets:+$_nnets }$_n"
					done
					uci -q set "firewall.@zone[$_zi].network=$_nnets"
					;;
			esac
			_zi=$((_zi + 1))
		done

		_zi=0
		_target_zi=""
		while :; do
			_zname=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null)
			[ -z "$_zname" ] && break
			if [ "$_zname" = "$_zone_val" ]; then
				_target_zi="$_zi"
				break
			fi
			_zi=$((_zi + 1))
		done
		if [ -n "$_target_zi" ]; then
			_nets=$(uci -q get "firewall.@zone[$_target_zi].network" 2>/dev/null)
			case " $_nets " in
				*" $_name "*) ;;
				*)
					_nets="${_nets:+$_nets }$_name"
					uci -q set "firewall.@zone[$_target_zi].network=$_nets"
					;;
			esac
			if [ -n "$_mssfix_val" ]; then
				uci -q set "firewall.@zone[$_target_zi].mtu_fix=$_mssfix_val"
			fi
		fi
		uci -q set "network.$_name.zone=$_zone_val"
	elif [ -n "$_mssfix_val" ]; then
		_zi=0
		while :; do
			_zname=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null)
			[ -z "$_zname" ] && break
			_nets=$(uci -q get "firewall.@zone[$_zi].network" 2>/dev/null)
			case " $_nets " in
				*" $_name "*)
					uci -q set "firewall.@zone[$_zi].mtu_fix=$_mssfix_val"
					break
					;;
			esac
			_zi=$((_zi + 1))
		done
	fi

	_effective_proto="$_proto_val"
	[ -z "$_effective_proto" ] && _effective_proto=$(uci -q get "network.$_name.proto" 2>/dev/null)
	_proto_changed=0
	if [ -n "$_proto_val" ] && [ "$_proto_val" != "$_old_proto_val" ]; then
		_proto_changed=1
	fi
	_iface_clear_opt() {
		case " $_seen_keys " in
			*" $1 "*) ;;
			*) uci -q delete "network.$_name.$1" ;;
		esac
	}
	if [ "$_create" != 1 ]; then
		case "$_effective_proto" in
			static|xray) ;;
			*)
				for _ck in ipaddr netmask gateway broadcast; do
					_iface_clear_opt "$_ck"
				done
				;;
		esac
		case "$_effective_proto" in
			pppoe|pptp|l2tp) ;;
			*)
				for _ck in username password pppd_options server; do
					_iface_clear_opt "$_ck"
				done
				;;
		esac
		case "$_effective_proto" in
			pptp|l2tp) ;;
			*)
				if [ "$_proto_changed" = 1 ]; then
					uci -q delete "network.$_name.interface"
					uci -q delete "network.$_name.pilot_uplink"
					uci -q delete "network.pilot_uplink_${_name}"
					uci -q delete "network.pilot_uplink_rule_${_name}"
					uci -q delete "firewall.pilot_gre_${_name}" 2>/dev/null || true
				fi
				;;
		esac
		if [ "$_effective_proto" != "dhcpv6" ]; then
			_iface_clear_opt reqprefix
		else
			for _ck in ip6addr ip6gw ip6prefix; do
				_iface_clear_opt "$_ck"
			done
		fi
		if [ "$_proto_changed" = 1 ]; then
			_iface_clear_opt dns
		fi
	fi

	if [ "$_effective_proto" = "pptp" ] || [ "$_effective_proto" = "l2tp" ]; then
		uci -q set "network.$_name.defaultroute=0"
	fi

	if [ "$_has_uplink" = 1 ] || { [ -n "$_server_val" ] && [ "$_server_val" != "$_old_server_val" ]; }; then
		_eff_uplink="$_uplink_val"
		[ "$_has_uplink" = 0 ] && _eff_uplink="$_old_uplink_val"
		_eff_server="$_server_val"
		[ -z "$_eff_server" ] && _eff_server=$(uci -q get "network.$_name.server" 2>/dev/null)

		if [ "$_create" != 1 ] && { [ "$_has_uplink" = 1 ] && [ "$_eff_uplink" != "$_old_uplink_val" ] || [ -n "$_server_val" ] && [ "$_server_val" != "$_old_server_val" ]; }; then
			if [ -n "$_old_route_target" ]; then
				ip -4 route del "$_old_route_target" 2>/dev/null || true
				ip -4 route del "$_old_route_target" table 201 2>/dev/null || true
			elif [ -n "$_old_server_val" ] && valid_ipv4 "$_old_server_val"; then
				ip -4 route del "${_old_server_val}/32" 2>/dev/null || true
				ip -4 route del "${_old_server_val}/32" table 201 2>/dev/null || true
			fi
		fi

		if [ "$_effective_proto" = "pptp" ] || [ "$_effective_proto" = "l2tp" ]; then
			if [ -n "$_eff_uplink" ]; then
				[ "$_effective_proto" = "pptp" ] && uci -q set "network.$_name.interface=$_eff_uplink"
				uci -q set "network.$_name.pilot_uplink=$_eff_uplink"
				_srv_ip=""
				if valid_ipv4 "$_eff_server"; then
					_srv_ip="$_eff_server"
				elif [ -n "$_eff_server" ] && command -v nslookup >/dev/null 2>&1; then
					_srv_ip=$(nslookup "$_eff_server" 2>/dev/null | awk '
						/^Server:/ { in_ans = 0; next }
						/^Non-authoritative answer:/ || /^Name:/ { in_ans = 1; next }
						in_ans && /^Address/ {
							for (i = 2; i <= NF; i++) {
								if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
									print $i
									exit
								}
							}
						}
					')
				fi
				if [ -n "$_srv_ip" ]; then
					uci -q set "network.pilot_uplink_${_name}=route"
					uci -q set "network.pilot_uplink_${_name}.interface=$_eff_uplink"
					uci -q set "network.pilot_uplink_${_name}.target=${_srv_ip}/32"
					uci -q set "network.pilot_uplink_${_name}.table=201"
					uci -q set "network.pilot_uplink_${_name}.metric=0"
					uci -q set "network.pilot_uplink_rule_${_name}=rule"
					uci -q set "network.pilot_uplink_rule_${_name}.dest=${_srv_ip}/32"
					uci -q set "network.pilot_uplink_rule_${_name}.lookup=201"
					uci -q set "network.pilot_uplink_rule_${_name}.priority=50"
					_up_gw=""
					if command -v ifstatus >/dev/null 2>&1; then
						_up_gw=$(ifstatus "$_eff_uplink" 2>/dev/null | awk -F'"' '/"nexthop"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"/ { print $4; exit }')
					fi
					[ -z "$_up_gw" ] && _up_gw=$(uci -q get "network.${_eff_uplink}.gateway" 2>/dev/null)
					_up_proto=$(uci -q get "network.${_eff_uplink}.proto" 2>/dev/null)
					if [ -n "$_up_gw" ] && valid_ipv4 "$_up_gw" && [ "$_up_proto" != "pppoe" ]; then
						uci -q set "network.pilot_uplink_${_name}.gateway=$_up_gw"
					else
						uci -q delete "network.pilot_uplink_${_name}.gateway"
					fi
				fi
			else
				[ "$_effective_proto" = "pptp" ] && uci -q delete "network.$_name.interface"
				uci -q delete "network.$_name.pilot_uplink"
				uci -q delete "network.pilot_uplink_${_name}"
				uci -q delete "network.pilot_uplink_rule_${_name}"
			fi
		fi
	fi

	if [ "$_effective_proto" = "pptp" ]; then
		if [ "$_auto_gre_val" = "0" ]; then
			uci -q delete "firewall.pilot_gre_${_name}" 2>/dev/null || true
		elif [ "$_auto_gre_val" = "1" ] || [ "$_create" = 1 ]; then
			_gre_zone=""
			_eff_uplink_gre="$_uplink_val"
			[ "$_has_uplink" = 0 ] && _eff_uplink_gre=$(uci -q get "network.$_name.interface" 2>/dev/null)
			[ -z "$_eff_uplink_gre" ] && _eff_uplink_gre=$(uci -q get "network.$_name.pilot_uplink" 2>/dev/null)
			if [ -n "$_eff_uplink_gre" ]; then
				_gre_zone=$(uci -q get "network.$_eff_uplink_gre.zone" 2>/dev/null)
				if [ -z "$_gre_zone" ]; then
					_zi=0
					while :; do
						_zname=$(uci -q get "firewall.@zone[$_zi].name" 2>/dev/null)
						[ -z "$_zname" ] && break
						_znets=$(uci -q get "firewall.@zone[$_zi].network" 2>/dev/null)
						case " $_znets " in *" $_eff_uplink_gre "*) _gre_zone="$_zname"; break ;; esac
						_zi=$((_zi + 1))
					done
				fi
			fi
			[ -z "$_gre_zone" ] && _gre_zone="$_zone_val"
			[ -z "$_gre_zone" ] && _gre_zone=$(uci -q get "network.$_name.zone" 2>/dev/null)
			[ -z "$_gre_zone" ] && _gre_zone="wan"
			uci -q set "firewall.pilot_gre_${_name}=rule"
			uci -q set "firewall.pilot_gre_${_name}.name=RouterPilot GRE ($_name)"
			uci -q set "firewall.pilot_gre_${_name}.src=$_gre_zone"
			uci -q set "firewall.pilot_gre_${_name}.proto=gre"
			uci -q set "firewall.pilot_gre_${_name}.target=ACCEPT"
			uci -q set "firewall.pilot_gre_${_name}.family=ipv4"
		fi
	fi

	uci commit network >/dev/null 2>&1 || true
	uci commit firewall >/dev/null 2>&1 || true
	_is_vpn_edit=0
	case "$_proto_val" in
		amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp|xray) _is_vpn_edit=1 ;;
		*) is_vpn_if "$_name" && _is_vpn_edit=1 ;;
	esac
	if [ "$_is_vpn_edit" = 1 ]; then
		ensure_vpn_scripts || { echo "could not install vpn scripts" >&2; exit 1; }
		ensure_active_state
	fi
	# The app reloads in the background and rewrites one port only when the file differs.
	# Skipping here keeps the apply from waiting on netifd.
	if [ "$PILOT_SKIP_RELOAD" != 1 ]; then
		# Committed UCI that did not trigger reload is not a successful apply.
		trigger_config_change network || { echo "network reload failed" >&2; exit 1; }
		trigger_config_change firewall || { echo "fw4 reload failed" >&2; exit 1; }
		if [ "$_is_vpn_edit" = 1 ] && [ -x /etc/vpnsplit/tunnel-routes.sh ]; then
			/etc/vpnsplit/tunnel-routes.sh >/dev/null 2>&1 || true
		fi
	fi
	echo "ok"
	;;

network-restart)
	(sleep 1; /etc/init.d/network restart) >/dev/null 2>&1 &
	echo "ok"
	;;

upgrade-scripts)
	_us_bak_cs="/tmp/pilot-custom-scripts.bak.$$"
	_us_had_cs=0
	if [ -f "$CUSTOM_SCRIPTS_FILE" ]; then
		_us_had_cs=1
		_us_um=$(umask); umask 077
		cp -p "$CUSTOM_SCRIPTS_FILE" "$_us_bak_cs" 2>/dev/null || true
		umask "$_us_um"
	fi
	_PILOT_UPGRADE_CUSTOM=1
	_PILOT_UPGRADED_LIST=""
	_us_restore() {
		for _up in $_PILOT_UPGRADED_LIST; do
			if [ -f "${_up}.pre-pilot" ]; then
				mv -f "${_up}.pre-pilot" "$_up" 2>/dev/null || true
				chmod 755 "$_up" 2>/dev/null || true
			fi
		done
		if [ "$_us_had_cs" = 1 ] && [ -f "$_us_bak_cs" ]; then
			_us_um2=$(umask); umask 077
			mv -f "$_us_bak_cs" "$CUSTOM_SCRIPTS_FILE" 2>/dev/null || true
			umask "$_us_um2"
		elif [ "$_us_had_cs" = 0 ]; then
			rm -f "$CUSTOM_SCRIPTS_FILE" 2>/dev/null || true
		fi
		rm -f "$_us_bak_cs" 2>/dev/null || true
	}
	if ! ensure_route_sh || ! ensure_tunnel_routes_sh || ! ensure_bypass_hook; then
		_us_restore
		echo "failed to upgrade routing scripts" >&2
		exit 1
	fi
	rm -f "$_us_bak_cs" 2>/dev/null || true
	_us_csv=""
	for _up in $_PILOT_UPGRADED_LIST; do
		_us_csv="${_us_csv:+$_us_csv,}$_up"
		case "$_up" in
			/etc/vpnsplit/route.sh)
				[ -x "$_up" ] && "$_up" >/dev/null 2>&1 || true
				;;
			/etc/vpnsplit/tunnel-routes.sh)
				[ -x "$_up" ] && [ -n "$(list_vpns)" ] && "$_up" >/dev/null 2>&1 || true
				;;
			/etc/hotplug.d/iface/30-pc-bypass)
				[ -x "$_up" ] && ACTION=ifup "$_up" >/dev/null 2>&1 || true
				;;
		esac
	done
	_us_ep_p=""; _us_ep_b=""; _us_by=""
	if [ -f /etc/vpnsplit/tunnel-routes.sh ]; then
		_us_ep_p=$(_pilot_extract_var /etc/vpnsplit/tunnel-routes.sh PRIMARY_EP)
		_us_ep_b=$(_pilot_extract_var /etc/vpnsplit/tunnel-routes.sh BACKUP_EP)
	fi
	if [ -f /etc/hotplug.d/iface/30-pc-bypass ]; then
		_us_by=$(_pilot_extract_bypass_ips /etc/hotplug.d/iface/30-pc-bypass)
	fi
	_us_rem=$(current_custom_scripts)
	_us_sig=$(current_custom_scripts_sig)
	echo "upgraded=$_us_csv"
	echo "custom_scripts=$_us_rem"
	echo "custom_scripts_sig=$_us_sig"
	echo "primary_ep=$_us_ep_p"
	echo "backup_ep=$_us_ep_b"
	echo "bypass_ips=$_us_by"
	;;

*)
	echo "unknown command" >&2
	exit 1
	;;
esac
exit 0
"""#
}
