# Sourced by OpenWrt sysupgrade before it builds the tar file list.
qmodem_sms_backup_error() {
	echo "Cannot safely back up QModem SMS history: $1" >&2
	exit 1
}

qmodem_sms_resume() {
	# Keep the writer stopped during the handoff to stage 2. A standalone
	# backup (including stdout streaming) or a failed upgrade must resume it.
	if [ -n "${CONF_BACKUP:-}" ] || [ "$1" -ne 0 ]; then
		/etc/init.d/qmodem-smsd start >&2
	fi
}

qmodem_sms_add_conffiles() {
	local list="$1" db attempts=0
	db="$(uci -q get qmodem_sms.main.database)" || db=/etc/qmodem/sms.sqlite3
	[ -n "$db" ] || db=/etc/qmodem/sms.sqlite3
	case "$db" in
		*[[:cntrl:]]*) qmodem_sms_backup_error "invalid database path" ;;
		/*) ;;
		*) qmodem_sms_backup_error "expected absolute database path" ;;
	esac
	[ ! -L "$db" ] || qmodem_sms_backup_error "use the real database path instead of a symlink"
	[ -f "$db" ] || return 0

	# A live WAL can change between tar reading the database and its WAL.
	# Do not stop the daemon for sysupgrade -l or start a disabled service.
	if [ "${CONF_BACKUP_LIST:-0}" != 1 ]; then
		if /etc/init.d/qmodem-smsd running >/dev/null 2>&1; then
			trap 'qmodem_sms_resume "$?"' EXIT
			/etc/init.d/qmodem-smsd stop >&2 || qmodem_sms_backup_error "stop failed"
		fi
		while pidof qmodem-smsd >/dev/null; do
			[ "$attempts" -lt 10 ] || qmodem_sms_backup_error "daemon still running"
			sleep 1
			attempts=$((attempts + 1))
		done
	fi

	# Rebuild entries possibly collected earlier by -c, -o or sysupgrade.conf.
	# SQLite reconstructs the shared-memory index from the WAL on first open.
	QMODEM_DB="$db" awk '
		BEGIN { db = ENVIRON["QMODEM_DB"] }
		$0 != db && $0 != db "-wal" && $0 != db "-shm"
	' "$list" > "$list.qmodem" &&
		printf '%s\n' "$db" >> "$list.qmodem" &&
		{ [ ! -s "$db-wal" ] || printf '%s\n' "$db-wal" >> "$list.qmodem"; } &&
		mv "$list.qmodem" "$list" || qmodem_sms_backup_error "cannot update file list"
}

sysupgrade_init_conffiles="$sysupgrade_init_conffiles qmodem_sms_add_conffiles"
