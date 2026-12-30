#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
fixture=${TMPDIR:-/tmp}/qmodem-voip-pacing-$$
trap 'rm -f "$fixture"' EXIT HUP INT TERM

${CC:-cc} -DQMODEM_VOIP_HOST_TEST -O2 -std=c11 -Wall -Wextra -Werror \
	-I"$root/src" -I"$root/../qmodem_media_common/include" \
	"$root/tests/long-call-pacing-fixture.c" \
	"$root/src/media_serial.c" \
	"$root/src/media_core.c" \
	-lm -pthread -o "$fixture"
"$fixture"
