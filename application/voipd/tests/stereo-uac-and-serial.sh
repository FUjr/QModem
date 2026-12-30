#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

mkdir -p "$TMP/sys/2-1/2-1:1.6/sound/card3" "$TMP/proc" "$TMP/dev"
printf '12d1\n' >"$TMP/sys/2-1/idVendor"
printf '15c1\n' >"$TMP/sys/2-1/idProduct"
printf '03-00: USB Audio : playback 1\n03-01: USB Audio : capture 1\n' >"$TMP/proc/pcm"

mkdir -p "$TMP/sys/3-1" "$TMP/sys/3-1:1.3/tty/ttyACM2"
printf '1e0e\n' >"$TMP/sys/3-1/idVendor"
printf '9001\n' >"$TMP/sys/3-1/idProduct"
printf '03\n' >"$TMP/sys/3-1:1.3/bInterfaceNumber"

${CC:-cc} -DQMODEM_VOIP_HOST_TEST -std=c11 -Wall -Wextra -Werror \
	-I"$ROOT/../qmodem_media_common/include" -I"$ROOT/src" \
	"$ROOT/tests/stereo-uac-and-serial-fixture.c" \
	"$ROOT/src/media_alsa.c" "$ROOT/src/media_serial.c" \
	"$ROOT/src/media_pcm_socket.c" "$ROOT/src/media_core.c" \
	-lm -pthread -o "$TMP/test"
"$TMP/test" "$TMP/sys" "$TMP/proc" "$TMP/dev"
