#!/bin/sh
# Resolve the same USB/PCIe data endpoint before either bridge setup or dialing.
# Interface enumeration does not require an active SIM or a successful PDP.
instance="$1"
case "$instance" in ''|*[!A-Za-z0-9_]*) exit 2;; esac
path="$("${QMODEM_UCI:-uci}" -q get "qmodem.$instance.path")" || exit 1
path="$(readlink -f "$path")" || exit 1
[ -d "$path" ] && [ "$path" != / ] || exit 1
endpoints="$(find "$path" -name net -type d 2>/dev/null |
    while IFS= read -r netdir; do
        for entry in "$netdir"/*; do
            [ -e "$entry" ] || continue
            # QMI mux devices expose net/wwan0/net/wwan0_1. Use the
            # child data interface instead of counting its parent twice.
            [ ! -d "$entry/net" ] || continue
            # Generic MHI exposes an auxiliary software path beside IP_HW0.
            case "$entry" in */mhi*_IP_SW*/net/*) continue;; esac
            printf '%s\n' "${entry##*/}"
        done
    done)"
# Independent endpoints remain ambiguous unless a PDP/mux index is requested.
[ -n "$endpoints" ] || exit 1
if [ "$(printf '%s\n' "$endpoints" | wc -l)" != 1 ]; then
    pdp_idx="${2:-$( "${QMODEM_UCI:-uci}" -q get "qmodem.$instance.pdp_index" 2>/dev/null || echo 1 )}"
    case "$pdp_idx" in ''|*[!0-9]*|0) pdp_idx=1 ;; esac
    mux_idx=$((pdp_idx - 1))
    matched="$(printf '%s\n' "$endpoints" | grep -E "(_${pdp_idx}|\.${pdp_idx}|qmimux${mux_idx})$" | head -n 1 || true)"
    [ -n "$matched" ] || exit 1
    endpoints="$matched"
fi
endpoint="$endpoints"
case "$endpoint" in ''|*[!A-Za-z0-9_.:-]*|lo|br-*|bqm*) exit 1;; esac
printf '%s\n' "$endpoint"
