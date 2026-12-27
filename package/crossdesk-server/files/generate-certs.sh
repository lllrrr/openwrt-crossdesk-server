#!/bin/sh
set -eu
set -f

# OpenWrt BusyBox ash/sh compatible self-signed CA + SAN server certificate generator.
# Usage: generate-certs.sh <PRIMARY_HOST_OR_IP> <OUTPUT_DIR> [EXTRA_IPS_CSV] [EXTRA_DOMAINS_CSV]
#
# The root CA (api.crossdesk.cn_root.crt / api.crossdesk.cn_root.key) is persisted
# and reused across runs so clients only need to import it once. The server leaf
# certificate is re-issued only when the existing one is missing, mismatched,
# near expiry, not signed by the current root CA, or does not cover the required SANs.

if [ "$#" -lt 1 ] || [ "$#" -gt 4 ]; then
	echo "Usage: $0 <PRIMARY_HOST_OR_IP> [OUTPUT_DIR] [EXTRA_IPS_CSV] [EXTRA_DOMAINS_CSV]" >&2
	exit 1
fi

PRIMARY_HOST="$1"
OUTPUT_DIR="${2:-$(pwd)}"
EXTRA_IPS="${3:-}"
EXTRA_DOMAINS="${4:-}"

if ! command -v openssl >/dev/null 2>&1; then
	echo "ERROR: openssl CLI not found (install openssl-util)" >&2
	exit 1
fi

is_valid_san_token() {
	[ -n "$1" ] || return 1
	case "$1" in
		*[!0-9A-Za-z._:-]*) return 1 ;;
	esac
	[ "${#1}" -le 253 ]
}

is_ipv4() {
	ip="$1"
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

ipv6_part_groups() {
	part="$1"
	allow_v4="${2:-1}"
	IPV6_PART_GROUPS=0
	[ -n "$part" ] || return 0
	old_ifs="$IFS"
	IFS=":"
	set -- $part
	IFS="$old_ifs"
	seg_count=$#
	seg_idx=0
	for seg in "$@"; do
		seg_idx=$((seg_idx + 1))
		case "$seg" in
			"") return 1 ;;
			*.*)
				[ "$allow_v4" = "1" ] || return 1
				[ "$seg_idx" -eq "$seg_count" ] || return 1
				is_ipv4 "$seg" || return 1
				IPV6_PART_GROUPS=$((IPV6_PART_GROUPS + 2))
				;;
			*)
				case "$seg" in
					*[!0-9a-fA-F]*|?????*) return 1 ;;
				esac
				IPV6_PART_GROUPS=$((IPV6_PART_GROUPS + 1))
				;;
		esac
	done
	return 0
}

is_ipv6() {
	v6="$1"
	case "$v6" in
		*:*:*) ;;
		*) return 1 ;;
	esac
	case "$v6" in
		*[!0-9a-fA-F:.]*|*:::*) return 1 ;;
	esac
	rest="${v6#*::}"
	case "$rest" in
		*::*) return 1 ;;
	esac
	case "$v6" in
		*::*)
			left="${v6%%::*}"
			right="${v6#*::}"
			ipv6_part_groups "$left" 0 || return 1
			left_groups="$IPV6_PART_GROUPS"
			ipv6_part_groups "$right" 1 || return 1
			[ $((left_groups + IPV6_PART_GROUPS)) -le 7 ]
			return $?
			;;
		*)
			ipv6_part_groups "$v6" 1 || return 1
			[ "$IPV6_PART_GROUPS" -eq 8 ]
			return $?
			;;
	esac
}

is_valid_domain_name() {
	dom="$1"
	is_valid_san_token "$dom" || return 1
	case "$dom" in
		*:*|.*|*.|-*|*-|*..*) return 1 ;;
	esac
	# Reject numeric dotted strings that are not valid IPv4 literals (e.g. 999.1.1.1)
	# rather than silently issuing them as DNS SANs.
	case "$dom" in
		*[!0-9.]*) ;;
		*) return 1 ;;
	esac
	old_ifs="$IFS"
	IFS="."
	set -- $dom
	IFS="$old_ifs"
	[ "$#" -ge 1 ] || return 1
	for label in "$@"; do
		case "$label" in
			''|-*|*-|*[!0-9A-Za-z._-]*) return 1 ;;
		esac
		[ "${#label}" -le 63 ] || return 1
	done
	return 0
}

san_list=""

append_san() {
	entry="$1"
	[ -n "$entry" ] || return 0
	case ",$san_list," in
		*",$entry,"*) return 0 ;;
	esac
	if [ -z "$san_list" ]; then
		san_list="$entry"
	else
		san_list="$san_list,$entry"
	fi
}

add_host_auto() {
	host="$1"
	[ -n "$host" ] || return 0
	if ! is_valid_san_token "$host"; then
		echo "ERROR: invalid host/IP character in '${host}'" >&2
		exit 1
	fi
	case "$host" in
		*:*)
			if ! is_ipv6 "$host"; then
				echo "ERROR: invalid IPv6 literal '${host}' (do not use brackets, zone ids or host:port)" >&2
				exit 1
			fi
			append_san "IP:$host"
			;;
		*)
			if is_ipv4 "$host"; then
				append_san "IP:$host"
			else
				is_valid_domain_name "$host" || {
					echo "ERROR: invalid primary host name '${host}'" >&2
					exit 1
				}
				append_san "DNS:$host"
			fi
			;;
	esac
}

add_csv_items() {
	kind="$1"
	csv="$2"
	[ -n "$csv" ] || return 0
	case "$csv" in
		,*|*,|*,,*)
			echo "ERROR: empty SAN entry in ${kind} list" >&2
			exit 1
			;;
	esac
	old_ifs="$IFS"
	IFS=","
	for item in $csv; do
		item="$(printf '%s' "$item" | sed 's/^[ \t]*//;s/[ \t]*$//')"
		if [ -z "$item" ]; then
			echo "ERROR: empty SAN entry in ${kind} list" >&2
			exit 1
		fi
		if ! is_valid_san_token "$item"; then
			echo "ERROR: invalid SAN entry '${item}'" >&2
			exit 1
		fi
		case "$kind" in
			IP)
				if ! is_ipv4 "$item" && ! is_ipv6 "$item"; then
					echo "ERROR: invalid IPv4/IPv6 address in EXTRA_IPS: '${item}' (no brackets or zone ids)" >&2
					exit 1
				fi
				append_san "IP:$item"
				;;
			DNS)
				if is_ipv4 "$item" || is_ipv6 "$item" || ! is_valid_domain_name "$item"; then
					echo "ERROR: invalid domain name in EXTRA_DOMAINS: '${item}'" >&2
					exit 1
				fi
				append_san "DNS:$item"
				;;
		esac
	done
	IFS="$old_ifs"
}

verify_cert_key_pair() {
	cert_file="$1"
	key_file="$2"
	[ -f "$cert_file" ] && [ -s "$cert_file" ] && [ -r "$cert_file" ] || return 1
	[ -f "$key_file" ] && [ -s "$key_file" ] && [ -r "$key_file" ] || return 1
	cert_pub="$(openssl x509 -in "$cert_file" -noout -pubkey 2>/dev/null)" || return 1
	key_pub="$(openssl pkey -in "$key_file" -pubout 2>/dev/null)" || return 1
	[ -n "$cert_pub" ] && [ "$cert_pub" = "$key_pub" ]
}

cert_covers_sans() {
	cc_cert="$1"
	old_ifs="$IFS"
	IFS=","
	for cc_entry in $san_list; do
		case "$cc_entry" in
			IP:*)
				cc_val="${cc_entry#IP:}"
				openssl x509 -in "$cc_cert" -noout -checkip "$cc_val" >/dev/null 2>&1 || { IFS="$old_ifs"; return 1; }
				;;
			DNS:*)
				cc_val="${cc_entry#DNS:}"
				openssl x509 -in "$cc_cert" -noout -checkhost "$cc_val" >/dev/null 2>&1 || { IFS="$old_ifs"; return 1; }
				;;
		esac
	done
	IFS="$old_ifs"
	return 0
}

add_host_auto "$PRIMARY_HOST"
add_csv_items "IP" "$EXTRA_IPS"
add_csv_items "DNS" "$EXTRA_DOMAINS"

if [ -z "$san_list" ]; then
	echo "ERROR: no valid host or IP provided for SAN" >&2
	exit 1
fi

mkdir -p "$OUTPUT_DIR"
STAGE_DIR="$(mktemp -d "${OUTPUT_DIR}/.gen.XXXXXX")"
chmod 0700 "$STAGE_DIR"

cleanup() {
	rm -rf "$STAGE_DIR"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

OUT_ROOT_CERT="${OUTPUT_DIR}/api.crossdesk.cn_root.crt"
OUT_ROOT_KEY="${OUTPUT_DIR}/api.crossdesk.cn_root.key"
OUT_BUNDLE="${OUTPUT_DIR}/api.crossdesk.cn_bundle.crt"
OUT_SERVER_KEY="${OUTPUT_DIR}/api.crossdesk.cn.key"

ROOT_KEY="${STAGE_DIR}/api.crossdesk.cn_root.key"
ROOT_CERT="${STAGE_DIR}/api.crossdesk.cn_root.crt"
SERVER_KEY="${STAGE_DIR}/api.crossdesk.cn.key"
SERVER_CSR="${STAGE_DIR}/api.crossdesk.cn.csr"
SERVER_LEAF="${STAGE_DIR}/api.crossdesk.cn_leaf.crt"
SERVER_BUNDLE="${STAGE_DIR}/api.crossdesk.cn_bundle.crt"
ROOT_CNF="${STAGE_DIR}/root.cnf"
SAN_CNF="${STAGE_DIR}/san.cnf"
ROOT_SRL="${STAGE_DIR}/api.crossdesk.cn_root.srl"

umask 077

# 1. Reuse a valid persisted root CA when possible; otherwise create a new one.
root_action="new"
if [ -f "$OUT_ROOT_CERT" ] && [ ! -L "$OUT_ROOT_CERT" ] && [ -s "$OUT_ROOT_CERT" ] \
	&& [ -f "$OUT_ROOT_KEY" ] && [ ! -L "$OUT_ROOT_KEY" ] && [ -s "$OUT_ROOT_KEY" ] \
	&& openssl x509 -in "$OUT_ROOT_CERT" -checkend 2592000 -noout >/dev/null 2>&1 \
	&& openssl x509 -in "$OUT_ROOT_CERT" -noout -text 2>/dev/null | grep -q 'CA:TRUE' \
	&& verify_cert_key_pair "$OUT_ROOT_CERT" "$OUT_ROOT_KEY"; then
	cp "$OUT_ROOT_CERT" "$ROOT_CERT"
	cp "$OUT_ROOT_KEY" "$ROOT_KEY"
	chmod 0600 "$ROOT_KEY"
	root_action="keep"
fi

if [ "$root_action" = "new" ]; then
	cat > "$ROOT_CNF" <<EOF
[ req ]
distinguished_name = req_distinguished_name
x509_extensions = v3_ca
prompt = no

[ req_distinguished_name ]
C = CN
ST = Zhejiang
L = Hangzhou
O = CrossDesk
OU = CrossDesk
CN = CrossDesk Self-Signed Root CA

[ v3_ca ]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
EOF
	openssl genrsa -out "$ROOT_KEY" 4096 >/dev/null 2>&1
	openssl req -x509 -new -nodes -key "$ROOT_KEY" -sha256 -days 3650 \
		-out "$ROOT_CERT" -config "$ROOT_CNF" -extensions v3_ca >/dev/null 2>&1
	chmod 0600 "$ROOT_KEY"
	chmod 0644 "$ROOT_CERT"
fi

# 2. Reuse the existing server certificate only if it matches the root CA,
#    matches its private key, is not near expiry and covers all required SANs.
leaf_action="new"
if [ "$root_action" = "keep" ] \
	&& [ -f "$OUT_BUNDLE" ] && [ ! -L "$OUT_BUNDLE" ] && [ -s "$OUT_BUNDLE" ] \
	&& [ -f "$OUT_SERVER_KEY" ] && [ ! -L "$OUT_SERVER_KEY" ] && [ -s "$OUT_SERVER_KEY" ] \
	&& verify_cert_key_pair "$OUT_BUNDLE" "$OUT_SERVER_KEY" \
	&& openssl x509 -in "$OUT_BUNDLE" -checkend 2592000 -noout >/dev/null 2>&1 \
	&& openssl verify -CAfile "$ROOT_CERT" "$OUT_BUNDLE" >/dev/null 2>&1 \
	&& cert_covers_sans "$OUT_BUNDLE"; then
	leaf_action="keep"
fi

if [ "$leaf_action" = "new" ]; then
	cn_value="$PRIMARY_HOST"
	[ "${#cn_value}" -le 64 ] || cn_value="CrossDesk Server"
	SUBJ="/C=CN/ST=Zhejiang/L=Hangzhou/O=CrossDesk/OU=CrossDesk/CN=${cn_value}"

	cat > "$SAN_CNF" <<EOF
[ req ]
default_bits = 2048
distinguished_name = req_distinguished_name
req_extensions = req_ext
prompt = no

[ req_distinguished_name ]
C = CN
ST = Zhejiang
L = Hangzhou
O = CrossDesk
OU = CrossDesk
CN = ${cn_value}

[ req_ext ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = ${san_list}
EOF

	openssl genrsa -out "$SERVER_KEY" 2048 >/dev/null 2>&1
	openssl req -new -key "$SERVER_KEY" -out "$SERVER_CSR" -subj "$SUBJ" >/dev/null 2>&1
	openssl x509 -req -in "$SERVER_CSR" -CA "$ROOT_CERT" -CAkey "$ROOT_KEY" \
		-CAcreateserial -CAserial "$ROOT_SRL" -out "$SERVER_LEAF" \
		-days 825 -sha256 -extfile "$SAN_CNF" -extensions req_ext >/dev/null 2>&1

	cat "$SERVER_LEAF" "$ROOT_CERT" > "$SERVER_BUNDLE"

	# Verify leaf signature, key pair and SAN coverage before publishing.
	openssl verify -CAfile "$ROOT_CERT" "$SERVER_LEAF" >/dev/null
	verify_cert_key_pair "$SERVER_LEAF" "$SERVER_KEY" || {
		echo "ERROR: generated certificate and key mismatch" >&2
		exit 1
	}
	cert_covers_sans "$SERVER_LEAF" || {
		echo "ERROR: generated certificate does not cover requested SANs" >&2
		exit 1
	}
	chmod 0600 "$SERVER_KEY"
	chmod 0644 "$SERVER_BUNDLE"
fi

# 3. Publish atomically in order: root CA -> server bundle -> server private key.
if [ "$root_action" = "new" ]; then
	mv -f "$ROOT_CERT" "$OUT_ROOT_CERT"
	mv -f "$ROOT_KEY" "$OUT_ROOT_KEY"
fi
if [ "$leaf_action" = "new" ]; then
	mv -f "$SERVER_BUNDLE" "$OUT_BUNDLE"
	mv -f "$SERVER_KEY" "$OUT_SERVER_KEY"
fi

echo "CrossDesk self-signed certificates ready:"
echo "  SAN:              ${san_list}"
if [ "$root_action" = "keep" ]; then
	echo "  Root CA:          reused ${OUT_ROOT_CERT}"
else
	echo "  Root CA:          generated ${OUT_ROOT_CERT}"
fi
if [ "$leaf_action" = "keep" ]; then
	echo "  Server cert:      reused ${OUT_BUNDLE}"
else
	echo "  Server cert:      generated ${OUT_BUNDLE}"
fi
echo "  Client root cert: ${OUT_ROOT_CERT}  <-- import this file on clients"
echo "  Server bundle:    ${OUT_BUNDLE}"
echo "  Server key:       ${OUT_SERVER_KEY}"
