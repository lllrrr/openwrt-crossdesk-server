#!/bin/sh
set -eu

# Resolve current public IPv4 according to UCI crossdesk.main.external_ip_mode
# and smoothly reload coturn only if the service is already running and IP changed.
#
# --sync exit codes:
#   0 updated/unchanged   2 service disabled     3 service not running
#   4 lock busy           5 IP resolve failed     6 coturn reload failed

STATE_DIR="/var/run/crossdesk"
STATE_FILE="${STATE_DIR}/external_ip"
LOCK_FILE="/var/lock/crossdesk-ip-sync.lock"
LOCK_DIR="/var/lock/crossdesk-ip-sync.lock.d"
LOCK_DIR_HELD=0

MODE="sync"
if [ "${1:-}" = "--print" ]; then
	MODE="print"
elif [ "${1:-}" = "--sync" ] || [ -z "${1:-}" ]; then
	MODE="sync"
else
	echo "Usage: $0 [--sync|--print]" >&2
	exit 1
fi

is_true() {
	case "${1:-}" in
		1|on|true|yes|enabled) return 0 ;;
		*) return 1 ;;
	esac
}

is_ipv4() {
	ip="${1:-}"
	case "$ip" in
		*[!0-9.]*|""|.*|*.|*..*) return 1 ;;
	esac
	old_ifs="$IFS"
	IFS="."
	set -- $ip
	IFS="$old_ifs"
	[ "$#" -eq 4 ] || return 1
	for oct in "$1" "$2" "$3" "$4"; do
		[ -n "$oct" ] || return 1
		[ "$oct" -ge 0 ] 2>/dev/null && [ "$oct" -le 255 ] 2>/dev/null || return 1
	done
	return 0
}

is_public_ipv4() {
	ip="${1:-}"
	is_ipv4 "$ip" || return 1
	old_ifs="$IFS"
	IFS="."
	set -- $ip
	IFS="$old_ifs"
	a="$1"
	b="$2"
	c="$3"
	# Reject unspecified, loopback, RFC1918, CGNAT 100.64/10, link-local,
	# documentation/benchmark/reserved ranges and multicast.
	[ "$a" -eq 0 ] && return 1
	[ "$a" -eq 10 ] && return 1
	[ "$a" -eq 127 ] && return 1
	[ "$a" -ge 224 ] && return 1
	[ "$a" -eq 100 ] && [ "$b" -ge 64 ] && [ "$b" -le 127 ] && return 1
	[ "$a" -eq 169 ] && [ "$b" -eq 254 ] && return 1
	[ "$a" -eq 172 ] && [ "$b" -ge 16 ] && [ "$b" -le 31 ] && return 1
	[ "$a" -eq 192 ] && [ "$b" -eq 0 ] && { [ "$c" -eq 0 ] || [ "$c" -eq 2 ]; } && return 1
	[ "$a" -eq 192 ] && [ "$b" -eq 88 ] && [ "$c" -eq 99 ] && return 1
	[ "$a" -eq 192 ] && [ "$b" -eq 168 ] && return 1
	[ "$a" -eq 198 ] && { [ "$b" -eq 18 ] || [ "$b" -eq 19 ]; } && return 1
	[ "$a" -eq 198 ] && [ "$b" -eq 51 ] && [ "$c" -eq 100 ] && return 1
	[ "$a" -eq 203 ] && [ "$b" -eq 0 ] && [ "$c" -eq 113 ] && return 1
	return 0
}

uci_get() {
	uci -q get "crossdesk.main.$1" 2>/dev/null || true
}

resolve_iface_ip() {
	iface="$1"
	ip=""
	if [ -r /lib/functions/network.sh ]; then
		. /lib/functions/network.sh
		network_flush_cache
		network_get_ipaddr ip "$iface" || ip=""
	fi
	printf '%s' "${ip:-}"
}

resolve_dns_ip() {
	host="$1"
	probe_url="$2"
	[ -n "$host" ] || return 0
	if ! command -v curl >/dev/null 2>&1; then
		logger -t crossdesk -p daemon.err "curl missing; cannot resolve DoH for external_ip_mode=dns"
		return 0
	fi
	# Let curl URL-encode the hostname and append parameters correctly even
	# when dns_probe_url already contains a query string.
	resp="$(curl -4 -fsSL --max-time 8 -H 'accept: application/dns-json' \
		-G --data-urlencode "name=${host}" --data-urlencode "type=A" \
		"$probe_url" 2>/dev/null || true)"
	[ -n "$resp" ] || return 0

	candidates=""
	if command -v jsonfilter >/dev/null 2>&1; then
		dns_status="$(printf '%s' "$resp" | jsonfilter -e '@.Status' 2>/dev/null || true)"
		[ "${dns_status:-}" = "0" ] || return 0
		candidates="$(printf '%s' "$resp" | jsonfilter -e '@.Answer[@.type=1].data' 2>/dev/null || true)"
	else
		candidates="$(printf '%s' "$resp" | tr '{}' '\n' | sed -n 's/.*"type"[[:space:]]*:[[:space:]]*1[^0-9].*"data"[[:space:]]*:[[:space:]]*"\([0-9.]*\)".*/\1/p')"
	fi

	for cand in $candidates; do
		if is_public_ipv4 "$cand"; then
			printf '%s' "$cand"
			return 0
		fi
	done
}

resolve_http_ip() {
	probe_url="$1"
	[ -n "$probe_url" ] || return 0
	if ! command -v curl >/dev/null 2>&1; then
		logger -t crossdesk -p daemon.err "curl missing; cannot probe external_ip_mode=http"
		return 0
	fi
	raw="$(curl -4 -fsSL --max-time 8 "$probe_url" 2>/dev/null || true)"
	for cand in $(printf '%s\n' "$raw" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n 5); do
		if is_public_ipv4 "$cand"; then
			printf '%s' "$cand"
			return 0
		fi
	done
}

resolve_external_ip() {
	ip_mode="$(uci_get external_ip_mode)"
	[ -n "$ip_mode" ] || ip_mode="iface"
	fallback_ip="$(uci_get external_ip)"
	wan_iface="$(uci_get wan_interface)"
	[ -n "$wan_iface" ] || wan_iface="wan"
	public_host="$(uci_get public_host)"
	dns_probe_url="$(uci_get dns_probe_url)"
	[ -n "$dns_probe_url" ] || dns_probe_url="https://223.5.5.5/resolve"
	ip_probe_url="$(uci_get ip_probe_url)"
	[ -n "$ip_probe_url" ] || ip_probe_url="https://api.ipify.org"

	resolved=""
	case "$ip_mode" in
		static)
			resolved="$fallback_ip"
			;;
		iface)
			resolved="$(resolve_iface_ip "$wan_iface")"
			;;
		dns)
			resolved="$(resolve_dns_ip "$public_host" "$dns_probe_url")"
			;;
		http)
			resolved="$(resolve_http_ip "$ip_probe_url")"
			;;
		*)
			logger -t crossdesk -p daemon.warn "Unknown external_ip_mode '${ip_mode}', falling back to external_ip"
			;;
	esac

	if is_ipv4 "$resolved"; then
		printf '%s' "$resolved"
		return 0
	fi
	if [ "${CROSSDESK_NO_FALLBACK:-0}" -eq 1 ]; then
		return 1
	fi
	if is_ipv4 "$fallback_ip"; then
		printf '%s' "$fallback_ip"
		return 0
	fi
	return 1
}

is_service_running() {
	command -v ubus >/dev/null 2>&1 || return 1
	command -v jsonfilter >/dev/null 2>&1 || return 1
	svc_json="$(ubus call service list '{"name":"crossdesk"}' 2>/dev/null || true)"
	[ -n "$svc_json" ] && [ "$svc_json" != "{}" ] || return 1
	srv_run="$(printf '%s' "$svc_json" | jsonfilter -e '@.crossdesk.instances.server.running' 2>/dev/null || true)"
	turn_run="$(printf '%s' "$svc_json" | jsonfilter -e '@.crossdesk.instances.coturn.running' 2>/dev/null || true)"
	[ "$srv_run" = "true" ] || [ "$turn_run" = "true" ]
}

release_lock() {
	if [ "$LOCK_DIR_HELD" = "1" ]; then
		rm -f "${LOCK_DIR}/pid" 2>/dev/null || true
		rmdir "$LOCK_DIR" 2>/dev/null || true
		LOCK_DIR_HELD=0
	fi
	return 0
}

acquire_dir_lock() {
	if mkdir "$LOCK_DIR" 2>/dev/null; then
		printf '%s\n' "$$" > "${LOCK_DIR}/pid" 2>/dev/null || true
		LOCK_DIR_HELD=1
		return 0
	fi

	# Recover a lock directory left behind by a killed process, but only when
	# its recorded owner is definitely no longer alive.
	if [ -f "${LOCK_DIR}/pid" ]; then
		holder="$(tr -d ' \t\r\n' < "${LOCK_DIR}/pid" 2>/dev/null || true)"
		case "$holder" in
			''|*[!0-9]*) ;;
			*)
				if ! kill -0 "$holder" 2>/dev/null; then
					stale="${LOCK_DIR}.stale.$$"
					if mv "$LOCK_DIR" "$stale" 2>/dev/null; then
						rm -rf "$stale" 2>/dev/null || true
						logger -t crossdesk -p daemon.warn "Removed stale IP sync lock owned by PID ${holder}"
						if mkdir "$LOCK_DIR" 2>/dev/null; then
							printf '%s\n' "$$" > "${LOCK_DIR}/pid" 2>/dev/null || true
							LOCK_DIR_HELD=1
							return 0
						fi
					fi
				fi
				;;
		esac
	fi
	return 1
}

if [ "$MODE" = "print" ]; then
	resolve_external_ip || exit 0
	exit 0
fi

mkdir -p /var/lock "$STATE_DIR"
if command -v flock >/dev/null 2>&1; then
	exec 9>"$LOCK_FILE"
	if ! flock -n 9; then
		logger -t crossdesk -p daemon.warn "Another IP sync is already running; skipping"
		printf 'busy\n'
		exit 4
	fi
else
	if ! acquire_dir_lock; then
		logger -t crossdesk -p daemon.warn "Another IP sync is already running; skipping"
		printf 'busy\n'
		exit 4
	fi
	trap 'release_lock' EXIT
	trap 'release_lock; exit 130' INT
	trap 'release_lock; exit 143' TERM
fi

enabled="$(uci_get enabled)"
if ! is_true "$enabled"; then
	printf 'disabled\n'
	exit 2
fi

if ! is_service_running; then
	printf 'not-running\n'
	exit 3
fi

new_ip="$(resolve_external_ip || true)"
if ! is_ipv4 "$new_ip"; then
	logger -t crossdesk -p daemon.warn "Failed to resolve external IPv4; skipping coturn reload"
	printf 'resolve-failed\n'
	exit 5
fi

old_ip=""
if [ -r "$STATE_FILE" ]; then
	old_ip="$(cat "$STATE_FILE" 2>/dev/null || true)"
fi

if [ "$new_ip" = "$old_ip" ]; then
	printf 'unchanged\n'
	exit 0
fi

logger -t crossdesk "Detected external IPv4 change (${old_ip:-none} -> ${new_ip}); reloading coturn"
if /etc/init.d/crossdesk reload_coturn "$new_ip" >/dev/null 2>&1; then
	if printf '%s\n' "$new_ip" > "${STATE_FILE}.tmp" 2>/dev/null && mv -f "${STATE_FILE}.tmp" "$STATE_FILE" 2>/dev/null; then
		printf 'updated\n'
	else
		logger -t crossdesk -p daemon.warn "coturn reloaded for ${new_ip}, but failed to persist ${STATE_FILE}"
		printf 'updated\n'
	fi
	exit 0
else
	logger -t crossdesk -p daemon.warn "Failed to reload coturn for IP ${new_ip}; keeping cached '${old_ip:-none}' for retry"
	printf 'reload-failed\n'
	exit 6
fi
