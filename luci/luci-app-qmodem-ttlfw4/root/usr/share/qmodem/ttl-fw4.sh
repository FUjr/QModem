#!/bin/sh

[ -f /etc/nftables.d/99-reset-ttl-from-br-lan.nft ] || return 0

# Either direction can add a connection to fw4's flowtable before postrouting.
handle=$(nft -a list chain inet fw4 forward | sed -nE \
    's/^[[:space:]]*meta l4proto \{ tcp, udp \} flow (add|offload) @ft # handle ([0-9]+)$/\2/p')
[ -n "$handle" ] || return 0
nft replace rule inet fw4 forward handle "$handle" \
    'iifname != "br-lan" oifname != "br-lan" meta l4proto { tcp, udp } flow add @ft'
