#!/bin/sh
# Compatibility shim: delegates to journal.sh and vendors/quectel_rm520n.sh.
_qv_lib=${QMODEM_VOIP_LIB_DIR:-/usr/lib/qmodem_voip}
[ -r "$_qv_lib/journal.sh" ] && . "$_qv_lib/journal.sh"
. "$_qv_lib/vendors/quectel_rm520n.sh"
