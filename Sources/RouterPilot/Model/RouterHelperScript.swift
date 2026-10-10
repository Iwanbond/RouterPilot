import Foundation

/// Shell helper that lives at /etc/vpnsplit/pilot.sh on the router. The app
/// uploads it on every connect, so the router always runs the version that
/// matches the app. BusyBox ash only: no bashisms.
enum RouterHelperScript {
    static let path = "/etc/vpnsplit/pilot.sh"

    static let text = #"""
#!/bin/sh
# RouterPilot helper. Installed by the Mac app on connect.
CMD=$1
[ -n "$CMD" ] && shift

case "$CMD" in

status)
	echo "hostname=$(uci -q get system.@system[0].hostname)"
	echo "uptime_s=$(cut -d. -f1 /proc/uptime)"
	echo "mem_avail_kb=$(awk '/MemAvailable/{print $2}' /proc/meminfo)"
	echo "temp_mc=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null)"
	echo "state=$(cat /tmp/vpnsplit.active 2>/dev/null)"
	echo "force=$(cat /etc/vpnsplit/force 2>/dev/null | tr -d ' \n')"
	echo "default_dev=$(ip route show default | awk 'NR==1{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"
	echo "watchdog=$(ps w | grep -c '[f]ailover.sh')"
	echo "zapret=$(ps w | grep -c '[n]fqws2')"
	echo "dns=$(uci -q get dhcp.@dnsmasq[0].server)"
	now=$(date +%s)
	for d in awg0 awg1; do
		if [ -d /sys/class/net/$d ]; then
			echo "${d}_present=1"
			echo "${d}_endpoint=$(uci -q get network.${d}_peer.endpoint_host):$(uci -q get network.${d}_peer.endpoint_port)"
			echo "${d}_addr=$(uci -q get network.$d.addresses)"
			hs=$(awg show $d latest-handshakes 2>/dev/null | awk '{print $2; exit}')
			if [ -n "$hs" ] && [ "$hs" -gt 0 ]; then
				echo "${d}_hs_age=$((now - hs))"
			else
				echo "${d}_hs_age=-1"
			fi
			t=$(awg show $d transfer 2>/dev/null | awk '{print $2, $3; exit}')
			echo "${d}_rx=${t% *}"
			echo "${d}_tx=${t#* }"
		else
			echo "${d}_present=0"
		fi
	done
	ping -c 1 -W 2 -I awg0 9.9.9.9 >/dev/null 2>&1 && echo awg0_probe=1 || echo awg0_probe=0
	ping -c 1 -W 2 -I awg1 9.9.9.10 >/dev/null 2>&1 && echo awg1_probe=1 || echo awg1_probe=0
	ping -c 1 -W 2 77.88.8.8 >/dev/null 2>&1 && echo ru_probe=1 || echo ru_probe=0
	dev=$(cat /tmp/vpnsplit.active 2>/dev/null)
	[ -z "$dev" ] && dev=awg0
	if [ "$dev" = wan ]; then
		echo "exit_ip=$(curl -s -m 5 https://ifconfig.me)"
	else
		echo "exit_ip=$(curl -s -m 5 --interface $dev https://ifconfig.me)"
	fi
	;;

devices)
	F=/etc/hotplug.d/iface/30-pc-bypass
	BY=$(sed -n 's/^BYPASS_IPS="\(.*\)"/\1/p' $F)
	inlist() { for x in $BY; do [ "$x" = "$1" ] && return 0; done; return 1; }
	while read exp mac ip name rest; do
		[ -n "$ip" ] || continue
		if inlist "$ip"; then b=1; else b=0; fi
		echo "$ip|$mac|$name|$b"
	done < /tmp/dhcp.leases
	i=0
	while uci -q get dhcp.@host[$i] >/dev/null 2>&1; do
		ip=$(uci -q get dhcp.@host[$i].ip)
		mac=$(uci -q get dhcp.@host[$i].mac)
		name=$(uci -q get dhcp.@host[$i].name)
		if [ -n "$ip" ]; then
			if inlist "$ip"; then b=1; else b=0; fi
			echo "$ip|$mac|$name|$b"
		fi
		i=$((i + 1))
	done
	for x in $BY; do
		grep -q " $x " /tmp/dhcp.leases 2>/dev/null || echo "$x|||1"
	done
	;;

set-bypass)
	ip=$1
	mode=$2
	F=/etc/hotplug.d/iface/30-pc-bypass
	case "$ip" in
		*[!0-9.]*|"") echo "bad ip" >&2; exit 1 ;;
	esac
	BY=$(sed -n 's/^BYPASS_IPS="\(.*\)"/\1/p' $F)
	NEW=""
	for x in $BY; do [ "$x" != "$ip" ] && NEW="$NEW$x "; done
	[ "$mode" = on ] && NEW="$NEW$ip "
	sed -i "s|^BYPASS_IPS=.*|BYPASS_IPS=\"$NEW\"|" $F
	ip rule del from $ip/32 table 200 2>/dev/null
	[ "$mode" = on ] && ip rule add from $ip/32 table 200 priority 100
	ip route flush cache 2>/dev/null
	# Existing flows are pinned by conntrack + flow offload and would keep the
	# old path until they end on their own. Drop them so the device re-routes
	# immediately. Local LAN traffic (printer, AirPlay, the router itself) is kept.
	dropped=0
	if command -v conntrack >/dev/null 2>&1; then
		for d in $(conntrack -L 2>/dev/null | grep -E "src=$ip " | awk '{for(i=1;i<=NF;i++) if($i ~ /^dst=/){sub("dst=","",$i); print $i; break}}' | sort -u); do
			case "$d" in 192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|224.*|239.*|255.*) continue ;; esac
			n=$(conntrack -D -s "$ip" -d "$d" 2>&1 | grep -oE '[0-9]+ flow entries' | grep -oE '[0-9]+')
			dropped=$((dropped + ${n:-0}))
		done
	fi
	echo "ok dropped=$dropped"
	;;

domains)
	# user-direct.conf is ours; bypass-vpn-domains.conf is the older hand-made
	# list. Show both, de-duplicated. Saving migrates everything into ours.
	sed -n 's|^server=/\([^/]*\)/.*|\1|p' /etc/dnsmasq.d/user-direct.conf /etc/dnsmasq.d/bypass-vpn-domains.conf 2>/dev/null | awk '!seen[$0]++'
	;;

set-domains)
	F=/etc/dnsmasq.d/user-direct.conf
	mkdir -p /root/pilot-backups
	{
		echo "# Managed by RouterPilot. These names bypass the tunnel."
		echo "# Resolved through Yandex so the answer comes from a Russian vantage point."
		list=""
		while read d; do
			d=$(echo "$d" | tr -d ' \r\t')
			[ -n "$d" ] || continue
			case "$d" in *[!A-Za-z0-9.-]*) continue ;; esac
			echo "server=/$d/77.88.8.8"
			list="$list/$d"
		done
		[ -n "$list" ] && echo "nftset=$list/inet#fw4#direct4"
	} > $F.tmp && mv $F.tmp $F
	[ -f /etc/dnsmasq.d/bypass-vpn-domains.conf ] && mv /etc/dnsmasq.d/bypass-vpn-domains.conf /root/pilot-backups/bypass-vpn-domains.conf.migrated 2>/dev/null
	/etc/init.d/dnsmasq restart >/dev/null 2>&1
	echo ok
	;;

apply-key)
	IF=$1
	CONF=$2
	case "$IF" in awg0|awg1) ;; *) echo "iface must be awg0 or awg1" >&2; exit 1 ;; esac
	[ -f "$CONF" ] || { echo "config not found" >&2; exit 1; }
	kv() { awk -F " = " -v key="$1" 'index($0, key " = ")==1 { sub(/^[^ ]* = /, ""); print; exit }' "$CONF"; }
	ADDR=$(kv Address)
	EP=$(kv Endpoint)
	EP_HOST=${EP%:*}
	EP_PORT=${EP##*:}
	for item in "$ADDR" "$EP_HOST" "$EP_PORT" "$(kv PrivateKey)" "$(kv PublicKey)" "$(kv Jc)"; do
		[ -n "$item" ] || { echo "config is missing a required field" >&2; exit 1; }
	done
	mkdir -p /root/pilot-backups
	uci export network > /root/pilot-backups/network-$(date +%Y%m%d-%H%M%S).uci
	uci set network.$IF=interface
	uci set network.$IF.proto="amneziawg"
	uci set network.$IF.private_key="$(kv PrivateKey)"
	uci set network.$IF.mtu="1280"
	uci set network.$IF.nohostroute="1"
	uci set network.$IF.addresses="$ADDR"
	uci set network.$IF.awg_jc="$(kv Jc)"
	uci set network.$IF.awg_jmin="$(kv Jmin)"
	uci set network.$IF.awg_jmax="$(kv Jmax)"
	uci set network.$IF.awg_s1="$(kv S1)"
	uci set network.$IF.awg_s2="$(kv S2)"
	uci set network.$IF.awg_s3="$(kv S3)"
	uci set network.$IF.awg_s4="$(kv S4)"
	uci set network.$IF.awg_h1="$(kv H1)"
	uci set network.$IF.awg_h2="$(kv H2)"
	uci set network.$IF.awg_h3="$(kv H3)"
	uci set network.$IF.awg_h4="$(kv H4)"
	I1=$(kv I1)
	if [ -n "$I1" ]; then uci set network.$IF.awg_i1="$I1"; else uci -q delete network.$IF.awg_i1; fi
	HPK=$(kv HeaderProtectionKey)
	if [ -n "$HPK" ]; then uci set network.$IF.awg_header_protection_key="$HPK"; else uci -q delete network.$IF.awg_header_protection_key; fi
	uci set network.$IF.awg_content_padding_addition="$(kv ContentPaddingAddition)"
	uci set network.$IF.awg_rekey_after_time="$(kv RekeyAfterTime)"
	uci set network.$IF.awg_rekey_timeout="$(kv RekeyTimeout)"
	uci set network.$IF.awg_reject_after_time="$(kv RejectAfterTime)"
	uci set network.$IF.awg_keepalive_timeout="$(kv KeepaliveTimeout)"
	uci set network.$IF.awg_max_handshake_attempts="$(kv MaxHandshakeAttempts)"
	uci set network.${IF}_peer=amneziawg_$IF
	uci set network.${IF}_peer.public_key="$(kv PublicKey)"
	PSK=$(kv PresharedKey)
	if [ -n "$PSK" ]; then uci set network.${IF}_peer.preshared_key="$PSK"; else uci -q delete network.${IF}_peer.preshared_key; fi
	uci set network.${IF}_peer.endpoint_host="$EP_HOST"
	uci set network.${IF}_peer.endpoint_port="$EP_PORT"
	uci set network.${IF}_peer.persistent_keepalive="$(kv PersistentKeepalive)"
	uci set network.${IF}_peer.route_allowed_ips="0"
	uci set network.${IF}_peer.allowed_ips="0.0.0.0/0"
	uci commit network
	if [ "$IF" = awg0 ]; then VAR=PRIMARY_EP; else VAR=BACKUP_EP; fi
	sed -i "s/^$VAR=.*/$VAR=$EP_HOST/" /etc/vpnsplit/tunnel-routes.sh
	EXCL=/opt/zapret2/ipset/zapret-hosts-user-exclude.txt
	[ -f "$EXCL" ] && ! grep -q "^$EP_HOST/32" "$EXCL" && echo "$EP_HOST/32" >> "$EXCL"
	GW=$(ip route show table main | awk '/via/ && /wan/ {print $3; exit}')
	[ -n "$GW" ] && ip route replace $EP_HOST/32 via $GW dev wan
	ifdown $IF
	ifup $IF
	sleep 8
	/etc/vpnsplit/tunnel-routes.sh
	now=$(date +%s)
	hs=$(awg show $IF latest-handshakes 2>/dev/null | awk '{print $2; exit}')
	if [ -n "$hs" ] && [ "$hs" -gt 0 ]; then echo "hs_age=$((now - hs))"; else echo "hs_age=-1"; fi
	echo "endpoint=$EP_HOST:$EP_PORT"
	echo "address=$ADDR"
	;;

journal)
	tail -n 300 /overlay/persistlog/failover.log 2>/dev/null
	;;

restart-watchdog)
	/etc/init.d/vpnfailover restart
	echo ok
	;;

# ---- settings -------------------------------------------------------------

settings)
	f=$(cat /etc/vpnsplit/force 2>/dev/null | tr -d ' \n')
	case "$f" in awg0|awg1|wan) echo "mode=$f" ;; *) echo "mode=auto" ;; esac
	echo "hostname=$(uci -q get system.@system[0].hostname)"
	echo "zonename=$(uci -q get system.@system[0].zonename)"
	echo "timezone=$(uci -q get system.@system[0].timezone)"
	echo "router_time=$(date '+%H:%M %d.%m.%Y')"
	echo "lan_ip=$(uci -q get network.lan.ipaddr)"
	echo "dhcp_start=$(uci -q get dhcp.lan.start)"
	echo "dhcp_limit=$(uci -q get dhcp.lan.limit)"
	echo "dhcp_lease=$(uci -q get dhcp.lan.leasetime)"
	if /etc/init.d/vpnfailover enabled 2>/dev/null; then echo "watchdog_enabled=1"; else echo "watchdog_enabled=0"; fi
	echo "watchdog_running=$(ps w | grep -c '[f]ailover.sh')"
	[ -x /etc/init.d/zapret2 ] && echo "zapret_installed=1" || echo "zapret_installed=0"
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
		echo "wifi${r}_clients=$(iwinfo phy$r-ap0 assoclist 2>/dev/null | grep -c 'dBm')"
	done
	;;

set-mode)
	m=$1
	case "$m" in
		auto) rm -f /etc/vpnsplit/force ;;
		awg0|awg1|wan) echo "$m" > /etc/vpnsplit/force ;;
		*) echo "mode must be auto, awg0, awg1 or wan" >&2; exit 1 ;;
	esac
	# Restart so the loop picks the new mode up right away instead of in 20 s.
	/etc/init.d/vpnfailover restart
	sleep 3
	echo "state=$(cat /tmp/vpnsplit.active 2>/dev/null)"
	;;

set-wifi)
	# set-wifi <0|1>; stdin: on=0|1, ssid=..., key=...  (missing lines keep current)
	r=$1
	case "$r" in 0|1) ;; *) echo "radio must be 0 or 1" >&2; exit 1 ;; esac
	[ -n "$(uci -q get wireless.radio$r)" ] || { echo "radio$r not found" >&2; exit 1; }
	W_ON=""; W_SSID=""; W_KEY=""; HAS_SSID=0; HAS_KEY=0
	while IFS= read -r line; do
		line=$(echo "$line" | tr -d '\r')
		k=${line%%=*}
		v=${line#*=}
		case "$k" in
			on) W_ON=$v ;;
			ssid) W_SSID=$v; HAS_SSID=1 ;;
			key) W_KEY=$v; HAS_KEY=1 ;;
		esac
	done
	# Validate everything before touching uci, so a bad value leaves nothing staged.
	if [ "$HAS_SSID" = 1 ]; then
		[ -n "$W_SSID" ] || { echo "ssid is empty" >&2; exit 1; }
		[ ${#W_SSID} -le 32 ] || { echo "ssid longer than 32 characters" >&2; exit 1; }
	fi
	if [ "$HAS_KEY" = 1 ]; then
		[ ${#W_KEY} -ge 8 ] || { echo "password shorter than 8 characters" >&2; exit 1; }
		[ ${#W_KEY} -le 63 ] || { echo "password longer than 63 characters" >&2; exit 1; }
	fi
	case "$W_ON" in
		1) uci set wireless.radio$r.disabled=0 ;;
		0) uci set wireless.radio$r.disabled=1 ;;
	esac
	[ "$HAS_SSID" = 1 ] && uci set wireless.default_radio$r.ssid="$W_SSID"
	[ "$HAS_KEY" = 1 ] && uci set wireless.default_radio$r.key="$W_KEY"
	mkdir -p /root/pilot-backups
	uci export wireless > /root/pilot-backups/wireless-$(date +%Y%m%d-%H%M%S).uci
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
	uci set system.@system[0].zonename="$zn"
	uci set system.@system[0].timezone="$tz"
	uci commit system
	/etc/init.d/system reload >/dev/null 2>&1
	echo "$tz" > /tmp/TZ
	echo "router_time=$(date '+%H:%M %d.%m.%Y')"
	;;

set-watchdog)
	case "$1" in
		on) /etc/init.d/vpnfailover enable; /etc/init.d/vpnfailover start ;;
		off) /etc/init.d/vpnfailover stop; /etc/init.d/vpnfailover disable ;;
		*) echo "on or off" >&2; exit 1 ;;
	esac
	echo ok
	;;

restart-wifi)
	wifi reload >/dev/null 2>&1
	echo ok
	;;

reboot)
	( sleep 2; reboot ) >/dev/null 2>&1 &
	echo ok
	;;

*)
	echo "unknown command" >&2
	exit 1
	;;
esac
exit 0
"""#
}
