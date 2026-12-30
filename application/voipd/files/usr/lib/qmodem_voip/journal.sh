#!/bin/sh
# Shared schema=3 journal helpers with SHA-256 checksum and backward-compatible reads.

qmodem_voip_journal_file() {
	printf '%s\n' "${QMODEM_VOIP_JOURNAL:-/var/lib/qmodem_voip/modem-safety.journal}"
}

qmodem_voip_journal_get() {
	local key=$1 file
	file=$(qmodem_voip_journal_file)
	[ -f "$file" ] || return 1
	awk -F= -v k="$key" '$1 == k { print substr($0, length(k) + 2); exit }' "$file"
}

qmodem_voip_journal_verify_checksum() {
	local file expected actual
	file=$(qmodem_voip_journal_file)
	[ -f "$file" ] || return 1
	expected=$(qmodem_voip_journal_get checksum)
	[ -n "$expected" ] || return 1
	actual=$(sed '/^checksum=/d' "$file" | sha256sum | awk '{ print $1 }')
	[ "$actual" = "$expected" ]
}

# Write a generic schema=3 Track A (zero-NV-write) or structured journal.
# Args: <phase> <driver> <profile_id> <slot> <bus> <method> <tier> <nv_mutated> [key=value ...]
qmodem_voip_journal_write_v3() {
	local phase=$1 driver=$2 profile_id=$3 slot=$4 bus=$5 method=$6 tier=$7 nv_mutated=$8
	local file tmp sum kv
	shift 8
	file=$(qmodem_voip_journal_file)
	mkdir -p "$(dirname "$file")" || return 1
	umask 077
	tmp=$(mktemp "${file}.XXXXXX") || return 1
	{
		printf 'schema=3\n'
		printf 'driver=%s\n' "$driver"
		printf 'profile_id=%s\n' "$profile_id"
		printf 'slot=%s\n' "$slot"
		printf 'bus=%s\n' "$bus"
		printf 'media_method=%s\n' "$method"
		printf 'support_tier=%s\n' "$tier"
		printf 'nv_mutated=%s\n' "$nv_mutated"
		printf 'phase=%s\n' "$phase"
		for kv in "$@"; do
			case "$kv" in
				*=*) printf '%s\n' "$kv" ;;
			esac
		done
	} > "$tmp" || { rm -f "$tmp"; return 1; }
	sum=$(sha256sum "$tmp" | awk '{ print $1 }') || { rm -f "$tmp"; return 1; }
	printf 'checksum=%s\n' "$sum" >> "$tmp" && mv "$tmp" "$file"
}

qmodem_voip_journal_read_v3() {
	local file schema
	file=$(qmodem_voip_journal_file)
	[ -f "$file" ] || return 1
	schema=$(qmodem_voip_journal_get schema)
	case "$schema" in
		3) qmodem_voip_journal_verify_checksum ;;
		2) qmodem_voip_journal_verify_checksum ;;
		*) return 1 ;;
	esac
}
